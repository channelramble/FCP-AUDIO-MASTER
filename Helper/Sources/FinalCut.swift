import AppKit
import ApplicationServices

/// A clip or title in the open timeline, as Final Cut describes it to assistive apps.
struct TimelineItem {
    let element: AXUIElement
    /// For example `AV-Clip: IMG_0602` or `Title: "Hi." - SF Outline`.
    let label: String
    /// Timeline timecode of the first frame and of the frame after the last.
    let start: String
    let end: String

    init(_ element: AXUIElement) {
        self.element = element
        label = element.string("AXDescription")
        let handles = element.children.filter { $0.role == "AXHandle" }
        start = handles.first { $0.string("AXDescription") == "Leading Edge" }?.string("AXValue") ?? ""
        end = handles.first { $0.string("AXDescription") == "Trailing Edge" }?.string("AXValue") ?? ""
    }

    var name: String { label.range(of: ": ").map { String(label[$0.upperBound...]) } ?? label }
    var isTitle: Bool { label.hasPrefix("Title: ") }
    var isCaption: Bool { isTitle && (name == "SF Outline" || name.hasSuffix(" - SF Outline")) }

    /// Timecode fields as numbers. Works for drop-frame and non-drop-frame alike when only ordering matters.
    static func fields(_ timecode: String) -> [Int] {
        timecode.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    /// True when the other item lies inside this item's span.
    func contains(_ other: TimelineItem) -> Bool {
        let a = Self.fields(start), b = Self.fields(end), c = Self.fields(other.start), d = Self.fields(other.end)
        guard a.count == 4, b.count == 4, c.count == 4, d.count == 4 else { return false }
        return !c.lexicographicallyPrecedes(a) && !b.lexicographicallyPrecedes(d)
    }

    /// Frames between two non-drop-frame timecodes at a whole frame rate. Nil for drop-frame timecode.
    static func frames(from first: String, to second: String, rate: Int) -> Int? {
        guard !first.contains(";"), !second.contains(";"), rate > 0 else { return nil }
        let a = fields(first), b = fields(second)
        guard a.count == 4, b.count == 4 else { return nil }
        func count(_ t: [Int]) -> Int { ((t[0] * 60 + t[1]) * 60 + t[2]) * rate + t[3] }
        return count(b) - count(a)
    }
}

/// The running editor and its open timeline.
struct FinalCut {
    let process: NSRunningApplication
    let application: AXUIElement
    let window: AXUIElement
    let area: AXUIElement
    let projectName: String

    // Browser grids can hold hundreds of thumbnails. Walking them makes every lookup slow.
    static let panelsToSkip: Set<String> = ["AXOutline", "AXTable", "AXLayoutArea", "AXTextArea", "AXBrowser", "AXGrid"]

    /// The Final Cut that runs. Both editions can be open: then it is the one in front, and while a window of the helper has the keyboard,
    /// the one that was. So a command that opens a window of its own asks for it before that.
    static var running: NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications.filter { finalCutIDs.contains($0.bundleIdentifier ?? "") && !$0.isTerminated }
        seen.lock()
        defer { seen.unlock() }
        let place = choice(among: apps.map { ($0.processIdentifier, $0.isActive) }, before: wasInFront)
        if let place, apps[place].isActive { wasInFront = apps[place].processIdentifier }
        return place.map { apps[$0] }
    }

    private static let seen = NSLock()
    nonisolated(unsafe) private static var wasInFront: pid_t?

    /// Which of several it is: the one in front, or else the one that was in front when they were last looked at.
    static func choice(among apps: [(process: pid_t, isActive: Bool)], before: pid_t?) -> Int? {
        apps.firstIndex { $0.isActive } ?? apps.firstIndex { $0.process == before } ?? apps.indices.first
    }

    /// What is said while macOS reports no window of Final Cut. It can be on its way back to it.
    static let elsewhere = "Final Cut's window is on another desktop. Bring it onto this one and try again."

    /// Looks for one element in a window without going into the browser.
    ///
    /// The browser lists every clip of the open event as an element of its own, well over a thousand in a large event.
    /// With a project open the timeline is found before the search gets there. With none open the search used to walk
    /// all of it, which took minutes: the helper seemed to hang where it should have said "Open a project".
    private static func find(in root: AXUIElement, depth: Int, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        if match(root) { return root }
        let role = root.role
        // Menus are never where the timeline is, and listing a menu's items makes Final Cut validate every one of them.
        guard depth > 0, !panelsToSkip.contains(role), role != "AXMenuBar", role != "AXMenu", role != "AXApplication" else { return nil }
        if role == "AXScrollArea", root.string("AXDescription") == "organizer" { return nil }
        for child in root.children {
            if let found = find(in: child, depth: depth - 1, match) { return found }
        }
        return nil
    }

    init() throws {
        guard AXIsProcessTrusted() else {
            throw CaptionError("Turn on FCP Toolkit in System Settings → Privacy & Security → Accessibility.")
        }
        guard let process = Self.running else { throw CaptionError("Final Cut Pro is not open.") }
        self.process = process
        application = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 3)
        // While the Mac's screen is locked, Final Cut's windows answer as if each were the whole app: its windows and its
        // menu bar, again and again without end. A search through that never comes back (found 2026-12-19, a rehearsal
        // started after the screen had locked ran for ten minutes without a word).
        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true {
            throw CaptionError("The Mac's screen is locked. Unlock it, then try again.")
        }
        let windows = (application.attribute("AXWindows") as? [AXUIElement] ?? []).filter { $0.role == "AXWindow" }
        // macOS reports no windows for an app whose windows are all on another desktop.
        guard !windows.isEmpty else { throw CaptionError(Self.elsewhere) }
        // The timeline can be on a second display.
        for window in windows {
            guard let area = Self.find(in: window, depth: 16, { $0.role == "AXLayoutArea" && $0.string("AXDescription") == "Project Timeline" }) else { continue }
            let project = Self.find(in: window, depth: 14) { $0.string("AXIdentifier").hasSuffix("/projectNamePopUpButton") }
            self.window = window
            self.area = area
            projectName = project?.string("AXTitle") ?? ""
            return
        }
        throw CaptionError("Open a project and click in its timeline.")
    }

    /// What scrolls the timeline, from 0 at its beginning to 1 at its end. There is none while all of it is in view.
    var bar: AXUIElement? {
        var parent = area.element("AXParent")
        while let current = parent, current.role != "AXScrollArea" { parent = current.element("AXParent") }
        return parent?.element("AXHorizontalScrollBar")
    }

    var selected: [AXUIElement] { area.attribute("AXSelectedChildren") as? [AXUIElement] ?? [] }

    func select(_ elements: [AXUIElement]) -> Bool {
        _ = area.set("AXFocused", kCFBooleanTrue)
        return area.set("AXSelectedChildren", elements as CFArray)
    }

    /// SF Outline titles in the timeline.
    func captions() -> [TimelineItem] { items { $0.hasPrefix("Title: ") && $0.hasSuffix("SF Outline") }.map(TimelineItem.init) }

    /// The clips and titles being drawn whose label is wanted. Their timecodes are not asked for: with hundreds that takes a while.
    func items(_ wanted: (String) -> Bool) -> [AXUIElement] {
        var result = [AXUIElement]()
        func collect(_ parent: AXUIElement) {
            for child in parent.children {
                switch child.role {
                case "AXLayoutItem": if wanted(child.string("AXDescription")) { result.append(child) }
                case "AXGroup": collect(child)
                default: break
                }
            }
        }
        collect(area)
        return result
    }

    /// Timecode under the playhead, read from the display below the viewer.
    var playhead: String? {
        // The display is not inside a scrolling panel. Skipping those keeps this quick when the browser lists hundreds of clips.
        window.firstDescendant(depth: 18, skipping: Self.panelsToSkip.union(["AXScrollArea"]), matching: {
            $0.string("AXDescription") == "Timecode LCD"
        })?.string("AXValue")
    }

    func menuItem(_ path: [String]) -> AXUIElement? {
        var menu = application.element("AXMenuBar")
        var item: AXUIElement?
        for title in path {
            item = menu?.children.first { $0.string("AXTitle").trimmingCharacters(in: CharacterSet(charactersIn: "….")) == title }
            guard item != nil else { return nil }
            menu = item?.children.first { $0.role == "AXMenu" }
        }
        return item
    }

    /// The window or sheet that is stopping Final Cut's menus from working, named the way Final Cut names it.
    /// With one open, for example Media Import, which opens by itself when a phone is plugged in, the Edit menu is switched off.
    var blockingWindow: String? {
        for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] {
            let subrole = window.string("AXSubrole"), title = window.string("AXTitle")
            if subrole == "AXDialog" || subrole == "AXSystemDialog" { return title.isEmpty ? "a dialog" : "its “\(title)” window" }
            if let sheet = window.children.first(where: { $0.role == "AXSheet" }) {
                let name = sheet.string("AXTitle")
                return name.isEmpty ? "a sheet" : "its “\(name)” sheet"
            }
        }
        return nil
    }

    /// Chooses a menu command, waiting briefly while Final Cut validates its menus.
    ///
    /// Some commands go to whatever part of the window has the keyboard, and are dimmed when that part has no use for them.
    /// With `inTimeline` the timeline is given the keyboard first, and again while Final Cut still refuses.
    func choose(_ path: [String], inTimeline: Bool = false) async throws {
        for attempt in 0..<20 {
            try Task.checkCancellation()
            if inTimeline, attempt % 5 == 0 {
                _ = area.set("AXFocused", kCFBooleanTrue)
                // The part that had the keyboard may offer the same command. Chosen too soon, it would go there.
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            if let item = menuItem(path), (item.attribute("AXEnabled") as? NSNumber)?.boolValue == true {
                if item.press() { return }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // Say what is in the way when something is. "Click in the timeline" would send the editor looking in the wrong place.
        if let blocking = blockingWindow { throw CaptionError("Final Cut has \(blocking) open, so it would not run “\(path.last ?? "")”. Close it, then try again.") }
        throw CaptionError("Final Cut would not run “\(path.last ?? "")”. Click in the timeline and try again.")
    }

    func isChecked(_ path: [String]) -> Bool {
        guard let mark = menuItem(path)?.string("AXMenuItemMarkChar") else { return false }
        return !mark.isEmpty
    }

    /// Name of the newest undoable action, for example `Undo Paste`.
    var undoTitle: String {
        application.element("AXMenuBar")?.children.first { $0.string("AXTitle") == "Edit" }?
            .children.first?.children.first?.string("AXTitle") ?? ""
    }
}
