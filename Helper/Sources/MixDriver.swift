import AppKit
import ApplicationServices

/// One change to make to a clip, addressed the way Final Cut shows the clip in its timeline.
struct ClipTarget {
    var id: String
    var name: String
    /// Timeline frame where Final Cut draws the clip's left edge.
    var start: Int
    var frames: Int
    var value: Int

    var key: String { "\(name)|\(start)" }
}

/// Drives Final Cut's timeline, menus and inspector for the audio balancer.
///
/// Final Cut only lets another app select a clip, or read its timecode, while that clip is drawn in
/// the timeline view. So every operation here scrolls the view to the clips it needs.
@MainActor
final class MixDriver {
    let fcp: FinalCut
    let project: String
    let rate: Int
    var totalFrames: Int
    private let scrollArea: AXUIElement
    /// The timeline's horizontal scroll bar. There is none while the whole timeline fits in the view, as after Zoom to Fit.
    private var bar: AXUIElement? { scrollArea.element("AXHorizontalScrollBar") }
    /// Frame count of the timecode the project starts at, once `calibrate` or `peekOrigin` has worked it out.
    private(set) var origin: Int?
    /// True once a drop-frame timecode has been seen in the timeline.
    private(set) var dropFrame = false
    private var zoomSteps = 0
    /// True when Final Cut would not zoom in the last time it was asked.
    private var zoomRefused = false
    private var inspectorContainers = [AXUIElement]()
    private var gainThumbnail: AXUIElement?
    private var openedEffects = false
    private var openedInspector = false
    /// True when this run closed an inspector the editor had open. It is opened again at the end.
    private var closedInspector = false
    private var earlierTab: String?
    private var startingScroll: CFTypeRef?
    var progress: (String) -> Void = { _ in }
    /// Every clip of the timeline, as read from it. Lining the view up with the timeline, and telling one clip
    /// from a neighbour of the same name, both need the clips that are not being changed too.
    var known = [ClipTarget]()

    init(fcp: FinalCut, rate: Int, totalFrames: Int) throws {
        self.fcp = fcp
        self.rate = rate
        self.totalFrames = max(totalFrames, 1)
        project = fcp.projectName
        var parent = fcp.area.element("AXParent")
        while let current = parent, current.role != "AXScrollArea" { parent = current.element("AXParent") }
        guard let scroll = parent else { throw CaptionError("Could not find the timeline's scrolling area.") }
        scrollArea = scroll
        startingScroll = scroll.element("AXHorizontalScrollBar")?.attribute("AXValue")
    }

    // MARK: Basics

    private func pause(_ milliseconds: UInt64) async throws {
        try Task.checkCancellation()
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    /// Stops the run if the editor switched to another project.
    func checkProject() throws {
        try Task.checkCancellation()
        try Self.check(project)
    }

    /// Throws unless Final Cut still shows the named project. When Final Cut cannot be read at all, as when the Mac's
    /// screen has locked in the middle of a run, the message says that and not that the project changed.
    static func check(_ project: String) throws {
        let now: FinalCut
        do { now = try FinalCut() } catch {
            throw CaptionError("\(error.localizedDescription) The run stopped there. Changes made so far are kept.")
        }
        guard now.projectName == project else {
            throw CaptionError("The open project changed, so the run stopped. Changes made so far are kept.")
        }
    }

    private func width(_ element: AXUIElement) -> Double {
        var size = CGSize.zero
        if let value = element.attribute("AXSize") { AXValueGetValue(value as! AXValue, .cgSize, &size) }
        return Double(size.width)
    }

    private var viewWidth: Double { width(scrollArea) }
    private var timelineWidth: Double { width(fcp.area) }
    private var pointsPerFrame: Double { timelineWidth / Double(totalFrames) }

    /// Converts a timeline timecode to a frame count. Handles drop-frame timecode, which uses semicolons.
    nonisolated static func frame(of timecode: String, rate: Int) -> Int? {
        let fields = TimelineItem.fields(timecode)
        guard fields.count == 4, rate > 0 else { return nil }
        let minutes = fields[0] * 60 + fields[1]
        var count = (minutes * 60 + fields[2]) * rate + fields[3]
        // Drop-frame timecode skips two frame numbers per 30 at the start of each minute, except every tenth.
        if timecode.contains(";") { count -= (rate / 15) * (minutes - minutes / 10) }
        return count
    }

    func frame(of timecode: String) -> Int? { Self.frame(of: timecode, rate: rate) }

    // MARK: Reading the whole timeline

    /// With only titles selected, Final Cut's Select All takes only titles. A title outside the
    /// viewport can still be selected even when AXSelectedChildren is empty. Clear the selection
    /// before every whole-timeline copy, then put back the selection Final Cut reported.
    static func copyTimeline(_ fcp: FinalCut) async throws -> Data {
        let pasteboard = NSPasteboard.general
        let type = NSPasteboard.PasteboardType(finalCutClipboardType)
        // Whatever was selected is selected again afterwards.
        let before = fcp.selected
        for attempt in 0..<4 {
            try Task.checkCancellation()
            try check(fcp.projectName)
            var data: Data?
            var failure: Error?
            var again = false
            do {
                guard await deselect(fcp) else {
                    throw CaptionError("Final Cut could not clear the timeline selection. Click an empty part of the timeline and try again.")
                }
                try Task.checkCancellation()
                try check(fcp.projectName)
                do {
                    try await fcp.choose(["Edit", "Select All"], inTimeline: true)
                } catch let error as CaptionError {
                    // Final Cut can be slow to take the keyboard. Unless a window is in the way, or this was the last try, try again.
                    if fcp.blockingWindow != nil || attempt == 3 { throw error }
                    again = true
                }
                if !again {
                    // A click as Final Cut settles used to turn a whole-project read into a single
                    // clip. A growing selection is expected on a busy timeline. A shrinking one isn't.
                    let initial = fcp.selected.count
                    try await Task.sleep(nanoseconds: 200_000_000)
                    let selecting = max(initial, fcp.selected.count)
                    try await Task.sleep(nanoseconds: 500_000_000)
                    try check(fcp.projectName)
                    guard fcp.selected.count >= selecting else {
                        throw CaptionError("The selection changed while reading the timeline. Try again without clicking or scrolling until the copy finishes.")
                    }
                    let change = pasteboard.changeCount
                    try await fcp.choose(["Edit", "Copy"])
                    for _ in 0..<80 where pasteboard.changeCount == change { try await Task.sleep(nanoseconds: 100_000_000) }
                    data = pasteboard.changeCount != change ? pasteboard.data(forType: type) : nil
                }
            } catch {
                failure = error
            }
            // Restore even after cancellation, but never apply the old selection to a new project.
            try check(fcp.projectName)
            await Self.restore(before, in: fcp)
            if let failure { throw failure }
            if again {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }
            if let data, data.count > 1000 { return data }
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }
        throw CaptionError("Final Cut would not copy the timeline. Click in the timeline and try again.")
    }

    /// Selects what was selected before, or nothing.
    ///
    /// Setting an empty selection from outside does not always take: after a copy with nothing selected beforehand,
    /// a whole 300-clip timeline was once left selected, one stray key away from being deleted. So the result is
    /// checked, and Final Cut's own Deselect All is the fallback.
    static func restore(_ selection: [AXUIElement], in fcp: FinalCut) async {
        if !selection.isEmpty, fcp.select(selection) {
            // A successful AX write can still leave everything selected. Check before returning.
            await Task { @MainActor in try? await Task.sleep(nanoseconds: 150_000_000) }.value
            if fcp.selected.count <= selection.count { return }
            guard (try? FinalCut())?.projectName == fcp.projectName else { return }
        }
        await deselect(fcp)
    }

    /// AX can acknowledge a clear without changing anything. Give focus time to move from
    /// the browser and use Final Cut's own menu if it still has something to deselect.
    /// Cleanup also runs after cancellation, so it needs an uncancelled task.
    @discardableResult
    private static func deselect(_ fcp: FinalCut) async -> Bool {
        _ = fcp.select([])
        return await Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            let path = ["Edit", "Deselect All"]
            let enabled = (fcp.menuItem(path)?.attribute("AXEnabled") as? NSNumber)?.boolValue == true
            if enabled || !fcp.selected.isEmpty {
                guard (try? FinalCut())?.projectName == fcp.projectName else { return false }
                do { try await fcp.choose(path) } catch {
                    // AX may have completed the clear while the command was being validated.
                    return fcp.blockingWindow == nil && fcp.selected.isEmpty &&
                        (fcp.menuItem(path)?.attribute("AXEnabled") as? NSNumber)?.boolValue == false
                }
                for _ in 0..<6 {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if fcp.selected.isEmpty { return true }
                }
                return false
            }
            return true
        }.value
    }

    // MARK: Zoom and scroll

    /// Zooms the timeline until one frame is at least `points` wide, remembering how far it went.
    ///
    /// The zoom goes to whatever has the keyboard. After the snapshot of the project that is most likely the browser, and until
    /// 3.5.2 a run ended right here when the timeline was zoomed out and Final Cut in front. A zoom that is refused all the
    /// same is no reason to end the run: the clips can be wide enough as they are, and the report names any that are not.
    func zoom(toPointsPerFrame points: Double) async throws {
        var guardCount = 0, misses = 0
        while pointsPerFrame < points, guardCount < 8, misses < 3 {
            try checkProject()
            let before = timelineWidth
            do {
                try await fcp.choose(["View", "Zoom In"], inTimeline: true)
            } catch let error as CaptionError {
                // A window in the way stops everything after this as well.
                if fcp.blockingWindow != nil { throw error }
                zoomRefused = true
                misses += 1
                continue
            }
            // Counted at once: a run stopped during the pause has to take this step back too.
            zoomSteps += 1
            guardCount += 1
            zoomRefused = false
            try await pause(700)
            // A timeline that does not fill the view is drawn as wide as the view, so a first step need not show.
            if timelineWidth <= before * 1.05 { misses += 1 }
        }
    }

    /// Puts the zoom, the scroll position, the panels and the selection back where they were.
    /// A stopped run is a cancelled task, and a cancelled task cannot choose menu commands. So the work is
    /// done in a task of its own, or stopping would leave the timeline zoomed in.
    func restoreView(selecting selection: [AXUIElement] = []) async {
        await Task { @MainActor in await self.putBack(selection) }.value
    }

    private func putBack(_ selection: [AXUIElement]) async {
        // If the editor moved to another project, this view is not ours to change.
        func stillOurs() -> Bool { (try? FinalCut())?.projectName == project }
        guard stillOurs() else { return }
        for _ in 0..<max(zoomSteps, 0) where stillOurs() {
            try? await fcp.choose(["View", "Zoom Out"], inTimeline: true)
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        zoomSteps = 0
        guard stillOurs() else { return }
        if let startingScroll, let bar { _ = bar.set("AXValue", startingScroll) }
        if openedEffects, fcp.isChecked(["Window", "Show in Workspace", "Effects"]) {
            try? await fcp.choose(["Window", "Show in Workspace", "Effects"])
            openedEffects = false
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let reselected = !selection.isEmpty && fcp.select(selection)
        if !reselected { await Self.restore([], in: fcp) }
        // The inspector's tabs only exist while a clip is selected, and Final Cut builds them anew for each selection.
        // So the tab that was showing is found again by its name, once the selection is back.
        if reselected, let earlierTab {
            try? await Task.sleep(nanoseconds: 400_000_000)
            let quick = FinalCut.panelsToSkip.union(["AXScrollArea"])
            if let tab = search(fcp.window, skipping: quick, depth: 18, { $0.role == "AXCheckBox" && $0.string("AXDescription") == earlierTab }),
               (tab.attribute("AXValue") as? NSNumber)?.boolValue == false {
                _ = tab.press()
            }
        }
        earlierTab = nil
        // The inspector ends as the editor had it: open if this run closed it, closed if this run opened it.
        if let toggle = inspectorToggle(), let open = (toggle.attribute("AXValue") as? NSNumber)?.boolValue {
            if closedInspector ? !open : (openedInspector && open) { _ = toggle.press() }
        }
        openedInspector = false
        closedInspector = false
    }

    /// Closes the inspector if it is open, before a snapshot of the project is made.
    ///
    /// Final Cut selects the new snapshot in the browser. An open inspector switches to that snapshot and stays on it:
    /// a clip selected from outside no longer shows there, so the inspector has no Audio tab and every step that
    /// needs it fails. A closed inspector shows the selected clip when it is opened.
    func closeInspector() async {
        guard let toggle = inspectorToggle(), (toggle.attribute("AXValue") as? NSNumber)?.boolValue == true else { return }
        _ = toggle.press()
        closedInspector = true
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    private func scroll(to fraction: Double) async throws {
        // With no scroll bar the whole timeline is in view already.
        guard let bar else { return }
        _ = bar.set("AXValue", max(0, min(1, fraction)) as CFNumber)
        try await pause(650)
    }

    /// Scrolls so the given timeline frame sits at `position` (0 left edge, 1 right edge) of the view.
    private func show(frame: Int, at position: Double = 0.4) async throws {
        let whole = timelineWidth, view = viewWidth
        let x = Double(frame) / Double(totalFrames) * whole
        try await scroll(to: (x - view * position) / max(whole - view, 1))
    }

    /// A clip Final Cut is drawing right now, with its edges in project frames.
    private struct Drawn {
        var name: String
        var start: Int
        var end: Int
        var element: AXUIElement
    }

    /// Clips Final Cut is drawing right now whose names are in `names`.
    private func drawn(named names: Set<String>) -> [Drawn] {
        var found = [Drawn]()
        func collect(_ parent: AXUIElement) {
            for child in parent.children {
                let role = child.role
                if role == "AXLayoutItem" {
                    let label = child.string("AXDescription")
                    let name = label.range(of: ": ").map { String(label[$0.upperBound...]) } ?? label
                    if !label.hasPrefix("Title: "), names.contains(name) {
                        let item = TimelineItem(child)
                        if item.start.contains(";") { dropFrame = true }
                        if let start = frame(of: item.start) {
                            let shift = origin ?? 0
                            found.append(Drawn(name: name, start: start - shift, end: (frame(of: item.end) ?? start) - shift, element: child))
                        }
                    }
                    collect(child)
                } else if role == "AXGroup" { collect(child) }
            }
        }
        collect(fcp.area)
        return found
    }

    /// Pairs targets with drawn clips. Sound files are not cut on frame boundaries, so a clip can be drawn one
    /// frame from where its timing says, and a clip under another can be drawn from where it becomes visible.
    /// A pairing that is not one-to-one is dropped, so the wrong clip is never changed.
    private func pair(_ targets: [ClipTarget], with drawn: [Drawn]) -> [(target: ClipTarget, element: AXUIElement)] {
        let wanted = Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Every clip of the timeline that shares a name with a target takes part, not only the targets. A drawn clip
        // that a neighbour has just as good a claim to is then seen to be contested, and nobody gets it.
        let names = Set(targets.map(\.name))
        var contenders = known.filter { names.contains($0.name) }
        let listed = Set(contenders.map(\.id))
        contenders += targets.filter { !listed.contains($0.id) }
        let chosen = Self.pairing(contenders.map { ($0.id, $0.name, $0.start, $0.frames) }, drawn: drawn.map { ($0.name, $0.start, $0.end) })
        return chosen.compactMap { id, index in wanted[id].map { ($0, drawn[index].element) } }
    }

    /// Which drawn clip each timeline clip is. A clip drawn exactly on its start is that clip, and no other clip may
    /// take it. A clip not found that way is looked for one frame off its start, then by its end, among the drawn
    /// clips nobody owns. A drawn clip that more than one timeline clip could be goes to none of them.
    nonisolated static func pairing(_ clips: [(id: String, name: String, start: Int, frames: Int)], drawn: [(name: String, start: Int, end: Int)]) -> [String: Int] {
        let byName = Dictionary(grouping: drawn.indices, by: { drawn[$0].name })
        var owners = [Int: [String]]()
        var unplaced = [(id: String, name: String, start: Int, frames: Int)]()
        for clip in clips {
            let exact = (byName[clip.name] ?? []).filter { drawn[$0].start == clip.start }
            if exact.count == 1 { owners[exact[0], default: []].append(clip.id) } else { unplaced.append(clip) }
        }
        var claims = [Int: [String]]()
        for clip in unplaced {
            let free = (byName[clip.name] ?? []).filter { owners[$0] == nil }
            let near = free.filter { abs(drawn[$0].start - clip.start) <= 1 }
            let byEnd = free.filter { abs(drawn[$0].end - (clip.start + clip.frames)) <= 1 }
            let chosen = near.count == 1 ? near : byEnd.count == 1 ? byEnd : []
            if let index = chosen.first { claims[index, default: []].append(clip.id) }
        }
        var result = [String: Int]()
        for (index, ids) in owners where ids.count == 1 { result[ids[0]] = index }
        for (index, ids) in claims where ids.count == 1 { result[ids[0]] = index }
        return result
    }

    /// Works out the timecode the project starts at, by lining up drawn clips with the clips read from the timeline.
    func calibrate(with targets: [ClipTarget]) async throws {
        guard origin == nil, !targets.isEmpty else { return }
        let ordered = targets.sorted { $0.start < $1.start }
        var views = [[Drawn]]()
        for sample in [ordered[ordered.count / 2], ordered[ordered.count / 4], ordered[0]] {
            try checkProject()
            try await show(frame: sample.start)
            views.append(drawn(named: Set(reference(targets).map(\.name))))
        }
        guard let found = offset(from: views.flatMap { $0 }, against: reference(targets)) else {
            throw CaptionError(zoomRefused
                ? "Final Cut would not zoom in, and its clips are drawn too small to tell apart. Click in the timeline, press ⌘+ a few times, then choose the command again. Nothing was changed."
                : "Could not line the timeline up with its clips. Nothing was changed.")
        }
        origin = found
    }

    /// Works out the project's starting timecode from the clips drawn right now, without moving the view.
    /// Used by a rehearsal, which must leave the editor's view alone. The origin stays unknown when too few clips are in view.
    func peekOrigin(with targets: [ClipTarget]) {
        guard origin == nil, !targets.isEmpty else { return }
        origin = offset(from: drawn(named: Set(reference(targets).map(\.name))), against: reference(targets))
    }

    /// The clips to line the view up with: the whole timeline when it is known, which leaves far less room for a coincidence.
    private func reference(_ targets: [ClipTarget]) -> [ClipTarget] { known.isEmpty ? targets : known }

    /// The offset between drawn timecodes and timeline frames that the drawn clips agree on, or nil when they do not clearly agree.
    private func offset(from drawn: [Drawn], against clips: [ClipTarget]) -> Int? {
        // The same clip seen in two views counts once.
        var seen = Set<String>()
        let unique = drawn.filter { seen.insert("\($0.name)|\($0.start)|\($0.end)").inserted }
        return Self.offset(drawn: unique.map { ($0.name, $0.start) }, clips: clips.map { ($0.name, $0.start) })
    }

    /// Each drawn clip votes for every offset that would put it on a clip of the same name. The true offset gets a vote
    /// from every drawn clip. A wrong one only gets votes by coincidence. The winner must be clear: at least two votes
    /// when more than one clip is drawn, and more votes than any other offset.
    nonisolated static func offset(drawn: [(name: String, start: Int)], clips: [(name: String, start: Int)]) -> Int? {
        let starts = Dictionary(grouping: clips, by: \.name).mapValues { Set($0.map(\.start)) }
        var votes = [Int: Int]()
        var voters = 0
        for item in drawn {
            guard let candidates = starts[item.name] else { continue }
            voters += 1
            for start in candidates { votes[item.start - start, default: 0] += 1 }
        }
        let ranked = votes.sorted { $0.value > $1.value }
        guard let best = ranked.first, best.value >= min(2, voters) else { return nil }
        if ranked.count > 1, ranked[1].value == best.value { return nil }
        return best.key
    }

    // MARK: The selection

    /// What is selected: how many clips, and which one when it is a single one.
    typealias Selection = (count: Int, label: String, start: String)

    /// What the driver selected last.
    private var chosen: Selection?

    private func selection(_ elements: [AXUIElement]) -> Selection {
        let one = elements.count == 1 ? TimelineItem(elements[0]) : nil
        return (elements.count, one?.label ?? "", one?.start ?? "")
    }

    /// Whether somebody has selected something else since. The menus and the inspector work on what is selected, so
    /// from then on a setting would go to a clip the run knows nothing about, and Undo neither. Until 3.4.2 it did.
    private func selectionMoved() -> Bool { chosen.map { Self.isAnother(selection(fcp.selected), than: $0) } ?? false }

    /// Only a selection that is plainly another one counts. With nothing to go by, the run goes on as it always has: every
    /// change is read back from the timeline afterwards, and what is missing is done again.
    nonisolated static func isAnother(_ now: Selection, than chosen: Selection) -> Bool {
        if now.count == 0 { return false }
        if now.count != chosen.count { return true }
        guard now.count == 1, !now.start.isEmpty, !chosen.start.isEmpty else { return false }
        return now.start != chosen.start || now.label != chosen.label
    }

    // MARK: What was changed

    /// The clips this run changed, or was about to. After a stopped run only these can differ from how they were, and any that
    /// got what was meant for one of these (`MixErrand`).
    private(set) var begun = Set<String>()
    /// Those of them since the last call that changes clips, or the last reading (`MixErrands` empties it).
    var lately = Set<String>()
    /// The clips it is changing at this very moment. Volume and Loudness go in small steps, so a run that is stopped can
    /// leave these halfway.
    private(set) var inHand = Set<String>()

    private func begin(_ ids: [String]) {
        begun.formUnion(ids)
        lately.formUnion(ids)
        inHand = Set(ids)
    }

    // MARK: Volume

    private func step(_ change: Int) async throws {
        let command = change > 0 ? "Up (+1 dB)" : "Down (-1 dB)"
        for _ in 0..<abs(change) {
            guard !selectionMoved() else { return }
            try await fcp.choose(["Modify", "Adjust Volume", command])
            try await pause(120)
        }
    }

    /// Changes clip volume in whole decibels, walking the timeline view along in sections.
    /// Returns the ids of the clips it could reach. Clips too narrow to pick out at this zoom are left for `visitVolume`.
    func sweepVolume(_ targets: [ClipTarget]) async throws -> Set<String> {
        var pending = [String: ClipTarget]()
        for target in targets where target.value != 0 { pending[target.id] = target }
        let names = Set(pending.values.map(\.name))
        var done = Set<String>()
        let stride = max(0.02, min(1, viewWidth / max(timelineWidth, 1)) * 0.6)
        var position = 0.0
        let sections = Int((1 / stride).rounded(.up)) + 1
        var section = 0
        while !pending.isEmpty {
            try checkProject()
            section += 1
            progress("Balancing audio: adjusting section \(min(section, sections)) of \(sections)…")
            try await scroll(to: position)
            var groups = [Int: [(String, AXUIElement)]]()
            for (target, element) in pair(Array(pending.values), with: drawn(named: names)) {
                groups[target.value, default: []].append((target.id, element))
            }
            for change in groups.keys.sorted() {
                let group = groups[change]!
                guard fcp.select(group.map(\.1)) else { continue }
                try await pause(280)
                guard fcp.selected.count == group.count else { continue }
                chosen = selection(group.map(\.1))
                begin(group.map(\.0))
                try await step(change)
                inHand = []
                for (id, _) in group { pending[id] = nil; done.insert(id) }
            }
            if position >= 1 { break }
            position += stride
        }
        _ = fcp.select([])
        return done
    }

    /// Finds one clip by jumping the view straight to it, and selects it.
    private func select(_ target: ClipTarget) async throws -> Bool {
        try checkProject()
        for position in [0.4, 0.15, 0.75] {
            try await show(frame: target.start, at: position)
            if let element = pair([target], with: drawn(named: [target.name])).first?.element, fcp.select([element]) {
                try await pause(350)
                if fcp.selected.count == 1 { chosen = selection([element]); return true }
            }
        }
        return false
    }

    /// Changes the volume of clips one at a time. Used for the few clips a sweep could not reach.
    func visitVolume(_ targets: [ClipTarget]) async throws -> Set<String> {
        var done = Set<String>()
        for (index, target) in targets.enumerated() where target.value != 0 {
            progress("Balancing audio: adjusting clip \(index + 1) of \(targets.count)…")
            if try await select(target) {
                begin([target.id])
                try await step(target.value)
                inHand = []
                done.insert(target.id)
            }
        }
        _ = fcp.select([])
        return done
    }

    // MARK: Inspector

    private func search(_ root: AXUIElement, skipping: Set<String>, depth: Int, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        root.firstDescendant(depth: depth, skipping: skipping, matching: match)
    }

    /// Any other clip drawn in the timeline.
    private func neighbour(of element: AXUIElement) -> AXUIElement? {
        var found: AXUIElement?
        func look(_ parent: AXUIElement) {
            for child in parent.children where found == nil {
                if child.role == "AXLayoutItem" {
                    if !CFEqual(child, element), !TimelineItem(child).isTitle { found = child }
                } else if child.role == "AXGroup" { look(child) }
            }
        }
        look(fcp.area)
        return found
    }

    /// Shows the Audio inspector for the selected clip and remembers where it lives in the window.
    /// The inspector only has an Audio tab while a clip is selected, so call this after selecting one.
    private func openAudioInspector() async throws {
        if !inspectorContainers.isEmpty, control("volume slider") != nil { return }
        let quick = FinalCut.panelsToSkip.union(["AXScrollArea"])
        let toggle = inspectorToggle()
        if let toggle, (toggle.attribute("AXValue") as? NSNumber)?.boolValue == false {
            _ = toggle.press()
            openedInspector = !closedInspector
            try await pause(700)
        }
        // What was found on the way, to say what is missing if the inspector cannot be used.
        var sawTab = false, sawInspector = false, reselected = false
        for _ in 0..<5 {
            if search(fcp.window, skipping: quick, depth: 18, { $0.role == "AXCheckBox" && $0.string("AXDescription") == "Audio Inspector" }) != nil { sawTab = true }
            if !sawTab, !reselected {
                // The inspector shows whatever was selected last, in the browser or the timeline. After a snapshot that
                // is the new snapshot in the browser. It stays so when the clip wanted now is the one that was selected
                // all along: selecting it again changes nothing, and neither does dropping the selection first.
                // Selecting another clip and then this one does bring the inspector back.
                reselected = true
                let chosen = fcp.selected
                if let first = chosen.first, let other = neighbour(of: first) {
                    _ = fcp.select([other])
                    try await pause(500)
                    _ = fcp.select(chosen)
                    try await pause(700)
                    continue
                }
            }
            if let tab = search(fcp.window, skipping: quick, depth: 18, { $0.role == "AXCheckBox" && $0.string("AXDescription") == "Audio Inspector" }),
               (tab.attribute("AXValue") as? NSNumber)?.boolValue == false {
                // Remember the tab that was showing, to put it back at the end.
                if earlierTab == nil {
                    earlierTab = tab.element("AXParent")?.children.first {
                        $0.role == "AXCheckBox" && $0.string("AXDescription").hasSuffix("Inspector") && ($0.attribute("AXValue") as? NSNumber)?.boolValue == true
                    }?.string("AXDescription")
                }
                _ = tab.press()
                try await pause(600)
            }
            // The inspector is itself a scrolling panel, so it is found before the search would skip into it.
            if let inspector = search(fcp.window, skipping: quick, depth: 18, { $0.role == "AXScrollArea" && $0.string("AXDescription") == "inspector" }) {
                sawInspector = true
                inspectorContainers = [inspector]
                while inspectorContainers.count < 5, let up = inspectorContainers.last?.element("AXParent"), up.role != "AXWindow" { inspectorContainers.append(up) }
                if control("volume slider") != nil { return }
            }
            try await pause(500)
        }
        // An inspector that shows something else, such as a project selected in the browser, has no Audio tab.
        if sawInspector { throw CaptionError("The Audio inspector shows no volume slider for the selected clip. Nothing more was changed.") }
        if sawTab || toggle == nil { throw CaptionError("Could not find the Audio inspector. Show the inspector (Command-4) and try again.") }
        throw CaptionError("The inspector is not showing the selected clip. Click a clip in the timeline, then try again.")
    }

    private func inspectorToggle() -> AXUIElement? {
        search(fcp.window, skipping: FinalCut.panelsToSkip.union(["AXScrollArea"]), depth: 16) { $0.role == "AXCheckBox" && $0.string("AXDescription") == "Show or hide the Inspector" }
    }

    /// A control in the inspector. Final Cut rebuilds the inspector for each selection, so this looks outward from where it was.
    private func control(_ description: String) -> AXUIElement? {
        for container in inspectorContainers where !container.role.isEmpty {
            if let found = container.firstDescendant(depth: 12, skipping: FinalCut.panelsToSkip, matching: { $0.string("AXDescription") == description }) { return found }
        }
        return nil
    }

    /// Switches the Loudness enhancement on or off on each clip. Returns the ids it changed.
    func switchLoudness(_ targets: [ClipTarget], on: Bool) async throws -> Set<String> {
        guard !targets.isEmpty else { return [] }
        var done = Set<String>()
        for (index, target) in targets.enumerated() {
            progress("Balancing audio: Loudness \(on ? "on" : "off"), clip \(index + 1) of \(targets.count)…")
            guard try await select(target) else { continue }
            try await pause(250)
            try await openAudioInspector()
            guard let box = control("loudness check box") else { continue }
            let wanted = on ? 1 : 0
            guard !selectionMoved() else { continue }
            if (box.attribute("AXValue") as? NSNumber)?.intValue != wanted {
                begin([target.id])
                _ = box.press()
                try await pause(400)
            }
            if (control("loudness check box")?.attribute("AXValue") as? NSNumber)?.intValue == wanted { done.insert(target.id) }
        }
        _ = fcp.select([])
        return done
    }

    // MARK: Loudness

    /// What Loudness should be on one clip. `shows` is the Amount the clip has now, when it has one: until the
    /// inspector shows that, it is still showing the clip before.
    struct LoudnessTarget {
        var clip: ClipTarget
        var on = true
        var amount: Double?
        var uniformity: Double?
        var shows: Double?
    }

    /// A control of the inspector that comes after another, before the next check box. Several sections of the Audio
    /// inspector have an "amount slider": the one for Loudness is the first after the Loudness check box.
    private func control(_ wanted: String, after anchor: String) -> AXUIElement? {
        for container in inspectorContainers where !container.role.isEmpty {
            var seen = false, found: AXUIElement?
            func walk(_ element: AXUIElement, _ depth: Int) {
                guard depth < 14, found == nil else { return }
                let description = element.string("AXDescription")
                if description == anchor { seen = true }
                else if seen, description == wanted { found = element; return }
                else if seen, description.hasSuffix("check box") { seen = false }
                for child in element.children { walk(child, depth + 1) }
            }
            walk(container, 0)
            if let found { return found }
        }
        return nil
    }

    /// The number a control shows, whether it holds a number or text such as "42.0".
    private func number(_ element: AXUIElement?) -> Double? {
        guard let value = element?.attribute("AXValue") else { return nil }
        return (value as? NSNumber)?.doubleValue ?? Self.number(in: value as? String ?? "")
    }

    /// The number in a field's text. In many regions it is written with a comma: until 3.4.2 "42,0" was read as 420.
    nonisolated static func number(in text: String) -> Double? {
        Double(text.replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".").filter { "0123456789.-".contains($0) })
    }

    /// Homes a slider in on the value the text field beside it shows.
    private func turn(_ slider: () -> AXUIElement?, shown: () -> Double?, to wanted: Double, within tolerance: Double) async throws -> Double? {
        guard let first = slider() else { return nil }
        if let now = shown(), abs(now - wanted) <= tolerance { return now }
        var low = (first.attribute("AXMinValue") as? NSNumber)?.doubleValue ?? 0
        var high = (first.attribute("AXMaxValue") as? NSNumber)?.doubleValue ?? 1
        // A straight guess first: these sliders run evenly from 0 to 100. The ends matter most, since halving never reaches them.
        let guess = low + (high - low) * max(0, min(1, wanted / 100))
        guard !selectionMoved() else { return nil }
        if slider()?.set("AXValue", guess as CFNumber) == true {
            try await pause(220)
            if let now = shown(), abs(now - wanted) <= tolerance { return now }
        }
        for _ in 0..<16 {
            let middle = (low + high) / 2
            guard !selectionMoved() else { return nil }
            guard slider()?.set("AXValue", middle as CFNumber) == true else { break }
            try await pause(200)
            guard let now = shown() else { break }
            if abs(now - wanted) <= tolerance { return now }
            if now < wanted { low = middle } else { high = middle }
        }
        return shown()
    }

    /// Sets the Loudness enhancement on each clip through the Audio inspector: its check box, Uniformity and Amount.
    /// Returns the ids of the clips whose controls then read as asked. The caller reads the timeline again to be sure.
    func setLoudness(_ targets: [LoudnessTarget]) async throws -> Set<String> {
        guard !targets.isEmpty else { return [] }
        var done = Set<String>()
        for (index, target) in targets.enumerated() {
            progress("Balancing audio: Loudness, clip \(index + 1) of \(targets.count)…")
            guard try await select(target.clip) else { continue }
            try await pause(250)
            try await openAudioInspector()
            guard control("loudness check box") != nil else { continue }
            func amountShown() -> Double? { number(control("amount scrubber", after: "loudness check box")) }
            func uniformityShown() -> Double? { number(control("uniformity scrubber", after: "loudness check box")) }
            // The inspector takes a moment to follow the selection. Set too soon, the Amount went to the clip before
            // (1 clip in 295 when this was done by hand). So wait until it shows what this clip is known to have.
            if let shows = target.shows {
                for _ in 0..<10 {
                    if let now = amountShown(), abs(now - shows) <= 0.6 { break }
                    try await pause(150)
                }
            }
            func ticked() -> Bool { (control("loudness check box")?.attribute("AXValue") as? NSNumber)?.intValue == 1 }
            guard !selectionMoved() else { continue }
            begin([target.clip.id])
            if ticked() != target.on {
                _ = control("loudness check box")?.press()
                try await pause(600)
            }
            guard ticked() == target.on else { continue }
            var fine = true
            if target.on {
                if let uniformity = target.uniformity {
                    let now = try await turn({ self.control("uniformity slider", after: "loudness check box") }, shown: uniformityShown, to: uniformity, within: 0.05)
                    fine = fine && now.map { abs($0 - uniformity) <= 0.6 } == true
                }
                if let amount = target.amount {
                    let now = try await turn({ self.control("amount slider", after: "loudness check box") }, shown: amountShown, to: amount, within: 0.5)
                    fine = fine && now.map { abs($0 - amount) <= 0.6 } == true
                }
            }
            inHand = []
            if fine { done.insert(target.clip.id) }
        }
        _ = fcp.select([])
        return done
    }

    // MARK: Voice Isolation

    /// What Voice Isolation should be on one clip. `shows` is the Amount the clip carries now, when it carries one.
    struct IsolationTarget {
        var clip: ClipTarget
        var on = true
        var amount: Double?
        var shows: Double?
    }

    /// The Voice Isolation check box of the Audio inspector, as accessibility describes it.
    static let isolationBox = "voice isolation check box"

    /// Sets the Voice Isolation enhancement on each clip through the Audio inspector: its check box and Amount.
    /// Returns the ids of the clips whose controls then read as asked. The caller reads the timeline again to be sure.
    func setIsolation(_ targets: [IsolationTarget]) async throws -> Set<String> {
        guard !targets.isEmpty else { return [] }
        var done = Set<String>()
        let box = Self.isolationBox
        for (index, target) in targets.enumerated() {
            progress("Reducing echo: Voice Isolation, clip \(index + 1) of \(targets.count)…")
            guard try await select(target.clip) else { continue }
            try await pause(250)
            try await openAudioInspector()
            guard control(box) != nil else { continue }
            func amountShown() -> Double? { number(control("amount scrubber", after: box)) }
            // The inspector takes a moment to follow the selection (see `setLoudness`).
            if let shows = target.shows {
                for _ in 0..<10 {
                    if let now = amountShown(), abs(now - shows) <= 0.6 { break }
                    try await pause(150)
                }
            }
            func ticked() -> Bool { (control(box)?.attribute("AXValue") as? NSNumber)?.intValue == 1 }
            guard !selectionMoved() else { continue }
            if ticked() != target.on {
                begin([target.clip.id])
                _ = control(box)?.press()
                try await pause(600)
            }
            guard ticked() == target.on else { continue }
            var fine = true
            if target.on, let amount = target.amount {
                begin([target.clip.id])
                let now = try await turn({ self.control("amount slider", after: box) }, shown: amountShown, to: amount, within: 0.5)
                fine = now.map { abs($0 - amount) <= 0.6 } == true
            }
            inHand = []
            if fine { done.insert(target.clip.id) }
        }
        _ = fcp.select([])
        return done
    }

    /// Sets a clip's volume to an exact value through the inspector. Used when undoing, where whole steps are not enough.
    func setVolume(_ targets: [(ClipTarget, Double)]) async throws -> Set<String> {
        guard !targets.isEmpty else { return [] }
        var done = Set<String>()
        func shown() -> Double? { number(control("volume scrubber")) }
        for (target, decibels) in targets {
            guard try await select(target) else { continue }
            try await pause(250)
            try await openAudioInspector()
            guard let slider = control("volume slider") else { continue }
            // The slider's travel is not linear in decibels, so home in on the value the inspector reports.
            let was = slider.attribute("AXValue")
            begin([target.id])
            var low = 0.0, high = 4.0
            for round in 0..<16 {
                let middle = (low + high) / 2
                guard !selectionMoved(), slider.set("AXValue", middle as CFNumber) else { break }
                try await pause(220)
                guard let now = shown() else {
                    // Nothing to go by: the first step alone would leave the clip at +6 dB, so it is taken back.
                    if round == 0, let was, !selectionMoved() { _ = slider.set("AXValue", was) }
                    break
                }
                if abs(now - decibels) < 0.06 { done.insert(target.id); break }
                if now < decibels { low = middle } else { high = middle }
            }
            inHand = []
        }
        _ = fcp.select([])
        return done
    }

    // MARK: Volume lines

    /// Final Cut's Paste Attributes dialog, once it is up.
    private func pasteAttributesDialog() async -> AXUIElement? {
        for _ in 0..<30 {
            let windows = fcp.application.attribute("AXWindows") as? [AXUIElement] ?? []
            if let dialog = windows.first(where: { $0.string("AXTitle") == "Paste Attributes" }) { return dialog }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// With the Paste Attributes dialog open: ticks Volume and nothing else, keeps the keyframes' timing, and pastes.
    /// If the dialog cannot be put exactly that way, it is cancelled and nothing is pasted.
    private func confirmVolumePaste() async -> Bool {
        guard let dialog = await pasteAttributesDialog() else { return false }
        var boxes = [AXUIElement](), radios = [AXUIElement](), buttons = [AXUIElement]()
        func collect(_ element: AXUIElement, _ depth: Int) {
            guard depth < 12 else { return }
            switch element.role {
            case "AXCheckBox": boxes.append(element)
            case "AXRadioButton": radios.append(element)
            case "AXButton": buttons.append(element)
            default: break
            }
            for child in element.children { collect(child, depth + 1) }
        }
        collect(dialog, 0)
        func isOn(_ element: AXUIElement) -> Bool { (element.attribute("AXValue") as? NSNumber)?.intValue == 1 }
        // The two headings tick themselves from what is under them.
        let items = boxes.filter { !["Video Attributes", "Audio Attributes"].contains($0.string("AXTitle")) }
        for box in items where isOn(box) != (box.string("AXTitle") == "Volume") {
            _ = box.press()
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        if let maintain = radios.first(where: { $0.string("AXTitle") == "Maintain" }), !isOn(maintain) { _ = maintain.press() }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let ticked = items.filter(isOn).map { $0.string("AXTitle") }
        let timed = radios.first { $0.string("AXTitle") == "Maintain" }.map(isOn) ?? false
        guard ticked == ["Volume"], timed, let paste = buttons.first(where: { $0.string("AXTitle") == "Paste" }), paste.press() else {
            _ = buttons.first { $0.string("AXTitle") == "Cancel" }?.press()
            return false
        }
        // The dialog goes when the paste is done.
        for _ in 0..<30 {
            let windows = fcp.application.attribute("AXWindows") as? [AXUIElement] ?? []
            if !windows.contains(where: { $0.string("AXTitle") == "Paste Attributes" }) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    /// The copied clip's level document: where it sits in the archive, and its text. Nil when the clip has none yet.
    /// A copy of a clip brings the clips connected to it along, and theirs must never be taken for it.
    private func levelDocument(in archive: KeyedArchive, clip id: String) -> (slot: Int, text: String)? {
        func document(_ index: Int) -> (Int, String)? {
            guard let stack = archive.reference(index, "audioEffects"), let channels = archive.reference(stack, "audioChannelsData"),
                  let slot = archive.entries(channels)["audioLevelChannelData"], let blob = archive.objects[slot].data,
                  let text = String(data: blob, encoding: .utf8), text.contains("<parameter name=\"Volume\"") else { return nil }
            return (slot, text)
        }
        // The clip itself, when it is in the copy under its identifier. Without a document it has none: say so.
        if let own = (1..<archive.objects.count).first(where: { archive.string($0, "persistentID") == id }) { return document(own) }
        // A copy that does not carry the identifier: the first document in it.
        return (1..<archive.objects.count).lazy.compactMap(document).first
    }

    /// Gives each clip the volume line made for it: a level that moves between the clip's parts, or one flat level,
    /// which also removes any volume keyframes. Returns the ids of the clips done.
    ///
    /// Final Cut has no command that sets a volume line, but it will paste one. So the clip is copied, the copy's
    /// volume is rewritten, and Paste Attributes puts that volume, and nothing else, back on the same clip.
    func applyVolumes(_ items: [(target: ClipTarget, curve: VolumeCurve)]) async throws -> Set<String> {
        guard !items.isEmpty else { return [] }
        let pasteboard = NSPasteboard.general
        let type = NSPasteboard.PasteboardType(finalCutClipboardType)
        var done = Set<String>()
        for (index, item) in items.enumerated() {
            progress("Balancing audio: evening out clip \(index + 1) of \(items.count)…")
            guard try await select(item.target) else { continue }
            try await pause(250)
            var written: Data?
            // A clip whose volume was never touched holds no level document yet. One step up gives it one.
            for attempt in 0..<2 {
                let change = pasteboard.changeCount
                try await fcp.choose(["Edit", "Copy"])
                for _ in 0..<40 where pasteboard.changeCount == change { try await pause(75) }
                guard pasteboard.changeCount != change, let copied = pasteboard.data(forType: type), var outer = try? BinaryPlist.read(copied).dict,
                      let inner = outer["ffpasteboardobject"]?.data, var archive = try? KeyedArchive(data: inner) else { break }
                if let document = levelDocument(in: archive, clip: item.target.id), let changed = item.curve.written(into: document.text) {
                    archive.objects[document.slot] = .data(Data(changed.utf8))
                    outer["ffpasteboardobject"] = .data(archive.data())
                    written = BinaryPlist.write(.dict(outer))
                    break
                }
                if attempt == 0 { begin([item.target.id]); try await step(1) }
            }
            guard let written, !selectionMoved() else { continue }
            try checkProject()
            begin([item.target.id])
            pasteboard.clearContents()
            pasteboard.setData(written, forType: type)
            try await fcp.choose(["Edit", "Paste Attributes"])
            // The dialog is answered in a task of its own. A run stopped at this moment would otherwise leave it open.
            if await Task(operation: { @MainActor in await self.confirmVolumePaste() }).value { done.insert(item.target.id) }
            inHand = []
            try await pause(250)
        }
        _ = fcp.select([])
        return done
    }

    // MARK: Gain effect

    /// Whether the Gain effect can be found in the Effects browser. Opens the browser to look, if it is closed.
    func hasGainEffect() async throws -> Bool { try await findGainEffect() }

    /// Makes the Effects browser visible and finds the Gain effect in it.
    private func findGainEffect() async throws -> Bool {
        if gainThumbnail != nil { return true }
        if !fcp.isChecked(["Window", "Show in Workspace", "Effects"]) {
            try await fcp.choose(["Window", "Show in Workspace", "Effects"])
            openedEffects = true
            try await pause(1200)
        }
        // The effect thumbnails sit in a grid, which ordinary searches skip because it is large.
        let skipped: Set<String> = ["AXLayoutArea", "AXOutline", "AXTable", "AXTextArea", "AXBrowser"]
        gainThumbnail = search(fcp.window, skipping: skipped, depth: 22) { $0.role == "AXImage" && $0.string("AXTitle") == "Gain" }
        return gainThumbnail != nil
    }

    /// Adds a Gain effect to each clip and sets its amount, or sets the amount of one the clip already has.
    /// Returns the ids done, or nil when the Gain effect is not listed in the Effects browser.
    func applyGain(_ targets: [ClipTarget], existing: Set<String>) async throws -> Set<String>? {
        guard !targets.isEmpty else { return [] }
        let needsEffect = targets.contains { !existing.contains($0.id) }
        if needsEffect {
            progress("Balancing audio: finding the Gain effect…")
            guard try await findGainEffect() else { return nil }
        }
        var names: CFArray?
        if let gainThumbnail { AXUIElementCopyActionNames(gainThumbnail, &names) }
        let apply = ((names as? [String]) ?? []).first { $0.contains("Apply to Selected") }
        var done = Set<String>()
        for (index, target) in targets.enumerated() {
            progress("Balancing audio: adding gain, clip \(index + 1) of \(targets.count)…")
            guard try await select(target) else { continue }
            try await pause(250)
            try await openAudioInspector()
            begin([target.id])
            if control("gain check box") == nil {
                guard !selectionMoved(), !existing.contains(target.id), let gainThumbnail, let apply,
                      AXUIElementPerformAction(gainThumbnail, apply as CFString) == .success else { continue }
                try await pause(700)
            }
            if control("gain [db] slider") == nil {
                guard !selectionMoved() else { continue }
                _ = control("toggle parameters")?.press()
                try await pause(500)
            }
            // The slider runs from -96 dB to +24 dB.
            guard let slider = control("gain [db] slider"), !selectionMoved(), slider.set("AXValue", ((Double(target.value) + 96) / 120) as CFNumber) else { continue }
            inHand = []
            try await pause(350)
            done.insert(target.id)
        }
        _ = fcp.select([])
        return done
    }
}
