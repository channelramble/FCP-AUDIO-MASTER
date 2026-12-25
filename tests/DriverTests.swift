import AppKit

/// Checks for what really drives Final Cut Pro (`FinalCut` and `MixDriver`), against a stand-in for its window: which part of it has the
/// keyboard, how wide the timeline is drawn, and which menu commands it takes then. The whole runs (tests/RunTests.swift) bring a driver
/// of their own, so until 3.5.2 nothing here ever zoomed, and a balance ended at "Final Cut would not run “Zoom In”". No window, no
/// clipboard and no permission is needed. tests/run.zsh puts it together.
enum Board { static let general = NSPasteboard(name: NSPasteboard.Name("fcp-toolkit-driver-\(ProcessInfo.processInfo.processIdentifier)")) }

/// Final Cut Pro as the driver sees it.
final class Editor {
    nonisolated(unsafe) static var now = Editor()
    enum Pane { case timeline, browser }

    /// What has the keyboard. The zoom commands go there.
    var keyboard = Pane.timeline
    /// A snapshot puts the browser on the new project, and with Final Cut in front the browser has the keyboard then.
    var inFront = true
    /// How often the timeline is offered the keyboard before it takes it, and how long that takes.
    var ignored = 0, handover = 0.03
    /// Whether the browser can zoom what it shows. With a project selected it cannot, and the commands are dimmed.
    var browserZooms = false
    /// Commands that are dimmed whatever has the keyboard, and a window that is in the way of all of them.
    var dimmed = Set<String>(), dialog: String?

    var project = "Check", frames = 20_000, view = 1_400.0, scroll = 0.25
    /// Points a frame is wide. Every step of the zoom changes it by the same factor.
    var scale = 0.3
    static let step = 1.5
    /// A timeline that is shorter than the view is drawn as wide as the view.
    var width: Double { max(view, scale * Double(frames)) }
    var browserSteps = 0, chosen = [String]()

    func takes(_ path: [String]) -> Bool {
        guard dialog == nil, !dimmed.contains(path.last!) else { return false }
        return !["Zoom In", "Zoom Out"].contains(path.last!) || keyboard == .timeline || browserZooms
    }

    func run(_ path: [String]) {
        chosen.append(path.last!)
        switch path.last! {
        case "Snapshot Project": if inFront { keyboard = .browser }
        case "Zoom In", "Zoom Out":
            let up = path.last! == "Zoom In"
            if keyboard == .timeline { scale *= up ? Self.step : 1 / Self.step } else { browserSteps += up ? 1 : -1 }
        default: break
        }
    }

    func offerKeyboard() {
        guard ignored == 0 else { ignored -= 1; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + handover) { self.keyboard = .timeline }
    }
}

/// Takes the place of the system's type, as in the caption checks.
final class AXUIElement {
    enum What: Equatable { case application, window, name, scroller, bar, area, menuBar, menu([String]), item([String]), dialog }
    let what: What
    init(_ what: What) { self.what = what }
    private var editor: Editor { Editor.now }

    static let menus: [([String], [String])] = [([], ["Edit", "View"]), (["Edit"], ["Undo", "Snapshot Project", "Deselect All"]), (["View"], ["Zoom In", "Zoom Out"])]

    var role: String {
        switch what {
        case .application: return "AXApplication"
        case .window, .dialog: return "AXWindow"
        case .name: return "AXPopUpButton"
        case .scroller: return "AXScrollArea"
        case .bar: return "AXScrollBar"
        case .area: return "AXLayoutArea"
        case .menuBar: return "AXMenuBar"
        case .menu: return "AXMenu"
        case .item: return "AXMenuItem"
        }
    }
    var children: [AXUIElement] {
        func items(_ path: [String]) -> [AXUIElement] { (Self.menus.first { $0.0 == path }?.1 ?? []).map { AXUIElement(.item(path + [$0])) } }
        switch what {
        case .window: return [AXUIElement(.name), AXUIElement(.scroller)]
        case .scroller: return [AXUIElement(.area)]
        case .menuBar: return items([])
        case .menu(let path): return items(path)
        case .item(let path): return path.count == 1 ? [AXUIElement(.menu(path))] : []
        default: return []
        }
    }
    func string(_ name: String) -> String {
        switch (what, name) {
        case (.area, "AXDescription"): return "Project Timeline"
        case (.name, "AXIdentifier"): return "check/projectNamePopUpButton"
        case (.name, "AXTitle"): return editor.project
        case (.item(let path), "AXTitle"): return path.last!
        case (.dialog, "AXTitle"): return editor.dialog ?? ""
        case (.dialog, "AXSubrole"): return "AXDialog"
        default: return ""
        }
    }
    func attribute(_ name: String) -> CFTypeRef? {
        func size(_ width: Double) -> CFTypeRef? { var size = CGSize(width: width, height: 100); return AXValueCreate(.cgSize, &size) }
        switch (what, name) {
        case (.application, "AXWindows"): return ([AXUIElement(.window)] + (editor.dialog == nil ? [] : [AXUIElement(.dialog)])) as CFArray
        case (.scroller, "AXSize"): return size(editor.view)
        case (.area, "AXSize"): return size(editor.width)
        case (.area, "AXSelectedChildren"): return [AXUIElement]() as CFArray
        case (.bar, "AXValue"): return editor.scroll as CFNumber
        case (.item(let path), "AXEnabled"): return editor.takes(path) as CFBoolean
        default: return nil
        }
    }
    func element(_ name: String) -> AXUIElement? {
        switch (what, name) {
        case (.application, "AXMenuBar"): return AXUIElement(.menuBar)
        case (.area, "AXParent"): return AXUIElement(.scroller)
        case (.scroller, "AXHorizontalScrollBar"): return editor.width > editor.view ? AXUIElement(.bar) : nil
        default: return nil
        }
    }
    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        if what == .area, name == "AXFocused" { editor.offerKeyboard() }
        if what == .bar, let value = value as? NSNumber { editor.scroll = value.doubleValue }
        return true
    }
    func press() -> Bool {
        guard case .item(let path) = what, editor.takes(path) else { return false }
        editor.run(path)
        return true
    }
    func firstDescendant(depth: Int, skipping: Set<String> = [], matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        if predicate(self) { return self }
        guard depth > 0, !skipping.contains(role) else { return nil }
        for child in children { if let found = child.firstDescendant(depth: depth - 1, skipping: skipping, matching: predicate) { return found } }
        return nil
    }
}

// The system's functions that take the type above. The Finder stands for a process that runs. Nothing is ever sent to it.
let finalCutIDs: Set<String> = ["com.apple.finder", "com.apple.loginwindow"]
func AXIsProcessTrusted() -> Bool { true }
func AXUIElementCreateApplication(_ process: pid_t) -> AXUIElement { AXUIElement(.application) }
@discardableResult func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ seconds: Float) -> AXError { .success }
@discardableResult func AXUIElementCopyActionNames(_ element: AXUIElement, _ names: inout CFArray?) -> AXError { .failure }
func AXUIElementPerformAction(_ element: AXUIElement, _ action: CFString) -> AXError { .failure }
/// This Mac's own screen may be locked.
func CGSessionCopyCurrentDictionary() -> CFDictionary? { nil }

@main @MainActor struct DriverTests {
    static var failures = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    /// A fresh window, and a driver for it.
    static func scene(_ change: (Editor) -> Void = { _ in }) throws -> (Editor, MixDriver, FinalCut) {
        let editor = Editor()
        change(editor)
        Editor.now = editor
        let fcp = try FinalCut()
        return (editor, try MixDriver(fcp: fcp, rate: 30, totalFrames: editor.frames), fcp)
    }
    /// What an attempt ended with. Nothing when it went through.
    static func outcome(_ work: () async throws -> Void) async -> String {
        do { try await work(); return "" } catch is CancellationError { return "stopped" } catch { return error.localizedDescription }
    }
    static func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0001 }

    static func main() async throws {
        // A balance and an echo run make a snapshot and then zoom in. The snapshot leaves the browser with the keyboard.
        for (name, change) in [("a snapshot", { _ in }),
                               ("a snapshot, and Final Cut is slow to hand the keyboard over", { $0.ignored = 1; $0.handover = 0.1 }),
                               ("a snapshot, with a browser that zooms too", { $0.browserZooms = true }),
                               ("a snapshot in the background", { $0.inFront = false })] as [(String, (Editor) -> Void)] {
            let (editor, driver, fcp) = try scene(change)
            try await fcp.choose(["Edit", "Snapshot Project"])
            let said = await outcome { try await driver.zoom(toPointsPerFrame: 0.5) }
            expect(said.isEmpty && editor.scale >= 0.5 && editor.browserSteps == 0, "zooming in after \(name): “\(said)”, \(editor.scale) points a frame, the browser went \(editor.browserSteps) steps")
            // The editor clicks in the browser before the run is over. The way back needs the timeline as well.
            editor.keyboard = .browser
            editor.scroll = 0.9
            await driver.restoreView()
            expect(close(editor.scale, 0.3) && editor.browserSteps == 0 && close(editor.scroll, 0.25), "the view after \(name): \(editor.scale) points a frame, scrolled to \(editor.scroll), the browser went \(editor.browserSteps) steps")
        }
        print("zoom after a snapshot: checked")

        // A timeline that is wide enough already is left alone, and one shorter than the view shows its first steps by nothing.
        do {
            let (editor, driver, _) = try scene { $0.scale = 0.6 }
            try await driver.zoom(toPointsPerFrame: 0.5)
            expect(editor.chosen.isEmpty, "a timeline that is wide enough: \(editor.chosen)")
            let (small, other, _) = try scene { $0.scale = 0.04 }
            let said = await outcome { try await other.zoom(toPointsPerFrame: 0.2) }
            expect(said.isEmpty && small.scale >= 0.2, "zooming in on a timeline shorter than the view: “\(said)”, \(small.scale) points a frame")
            await other.restoreView()
            expect(close(small.scale, 0.04), "its view afterwards: \(small.scale) points a frame")
        }

        // Final Cut will not zoom, whatever has the keyboard. That is no reason to give up: the clips can be wide enough as they are.
        do {
            let (editor, driver, _) = try scene { $0.dimmed = ["Zoom In"] }
            let said = await outcome { try await driver.zoom(toPointsPerFrame: 0.5) }
            expect(said.isEmpty, "a zoom that is refused for good: “\(said)”")
            // When they are not, the message says what would help.
            let lost = await outcome { try await driver.calibrate(with: [ClipTarget(id: "A", name: "Song", start: 0, frames: 30, value: 0)]) }
            expect(lost.contains("zoom") && lost.contains("Nothing was changed"), "with no clip to be told apart then: “\(lost)”")
            await driver.restoreView()
            expect(close(editor.scale, 0.3) && !editor.chosen.contains("Zoom Out"), "the view after that: \(editor.scale) points a frame, \(editor.chosen)")
            // With a zoom that worked, the same thing has another reason.
            let (_, plain, _) = try scene()
            let other = await outcome { try await plain.calibrate(with: [ClipTarget(id: "A", name: "Song", start: 0, frames: 30, value: 0)]) }
            expect(other == "Could not line the timeline up with its clips. Nothing was changed.", "no clip to be told apart, without any zoom: “\(other)”")
        }
        // A window in the way stops the rest as well, and is named.
        do {
            let (_, driver, _) = try scene { $0.dialog = "Media Import" }
            let said = await outcome { try await driver.zoom(toPointsPerFrame: 0.5) }
            expect(said == "Final Cut has its “Media Import” window open, so it would not run “Zoom In”. Close it, then try again.", "a window in the way: “\(said)”")
        }
        print("zoom that is refused: checked")

        // Stopped right after a step, and while Final Cut refuses.
        do {
            let (editor, driver, fcp) = try scene { $0.scale = 0.1 }
            try await fcp.choose(["Edit", "Snapshot Project"])
            let run = Task { @MainActor in await outcome { try await driver.zoom(toPointsPerFrame: 0.5) } }
            for _ in 0..<150 where !editor.chosen.contains("Zoom In") { try await Task.sleep(nanoseconds: 20_000_000) }
            run.cancel()
            let said = await run.value
            expect(said == "stopped" && editor.scale < 0.5, "stopped after the first step: “\(said)”, \(editor.scale) points a frame")
            await driver.restoreView()
            expect(close(editor.scale, 0.1), "the view after a stop: \(editor.scale) points a frame")

            let (_, other, _) = try scene { $0.dimmed = ["Zoom In"] }
            let refused = Task { @MainActor in await outcome { try await other.zoom(toPointsPerFrame: 0.5) } }
            try await Task.sleep(nanoseconds: 500_000_000)
            refused.cancel()
            let last = await refused.value
            expect(last == "stopped", "stopped while the zoom is refused: “\(last)”")
        }
        // The editor goes to another project. Its view is not touched.
        do {
            let (editor, driver, _) = try scene()
            try await driver.zoom(toPointsPerFrame: 0.5)
            editor.project = "Other"
            let scale = editor.scale
            let said = await outcome { try await driver.zoom(toPointsPerFrame: 2) }
            await driver.restoreView()
            expect(said.hasPrefix("The open project changed") && editor.scale == scale, "another project: “\(said)”, \(editor.scale) points a frame instead of \(scale)")
        }

        // Both editions of Final Cut can be open. The one in front counts, and while a window of the helper has the keyboard, the one that was.
        for (name, apps, before, wanted) in [("none", [], 7, nil), ("one, and it was never in front", [(7, false)], nil, 0), ("the second is in front", [(7, false), (9, true)], 7, 1), ("the first is in front", [(7, true), (9, false)], 9, 0),
                                             ("neither, and it was the second", [(7, false), (9, false)], 9, 1), ("neither, and it was one that has quit", [(7, false), (9, false)], 3, 0)] as [(String, [(pid_t, Bool)], pid_t?, Int?)] {
            let place = FinalCut.choice(among: apps.map { (process: $0.0, isActive: $0.1) }, before: before)
            expect(place == wanted, "\(name): \(String(describing: place))")
        }

        Board.general.releaseGlobally()
        print(failures == 0 ? "All checks of the driver passed." : "\(failures) checks of the driver failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
