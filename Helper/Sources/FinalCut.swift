import AppKit
import ApplicationServices

struct CaptionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct TimelineClip {
    let element: AXUIElement
    let label: String
    let start: String
    let end: String

    init(_ element: AXUIElement) {
        self.element = element
        label = element.string("AXDescription")
        let handles = element.children.filter { $0.role == "AXHandle" }
        start = handles.first { $0.string("AXDescription") == "Leading Edge" }?.string("AXValue") ?? ""
        end = handles.first { $0.string("AXDescription") == "Trailing Edge" }?.string("AXValue") ?? ""
    }

    var name: String {
        label.range(of: ": ").map { String(label[$0.upperBound...]) } ?? label
    }
    var isTitle: Bool { label.hasPrefix("Title: ") }
    var isOutline: Bool { isTitle && (name == "SF Outline" || name.hasSuffix(" - SF Outline")) }
    struct Key: Hashable { let label, start, end: String }
    var key: Key { Key(label:label, start:start, end:end) }

    var captionID: String {
        // FCP derives the displayed name from the first line. Adding outer quotes
        // may change only its opening mark when the title contains a hard return.
        let suffix = " - SF Outline"
        let body = name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
        let marks = CharacterSet(charactersIn: "\"“”").union(.whitespacesAndNewlines)
        return captionFingerprint(start, end, body.trimmingCharacters(in: marks))
    }

    func sourceID(in project: String) -> String {
        captionFingerprint(project, label, start, end)
    }

    func contains(_ clip: TimelineClip) -> Bool {
        // FCP exposes both handles in the project's display units, including drop-frame timecode.
        func parts(_ value: String) -> [Int] { value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) } }
        let a = parts(start), b = parts(end), c = parts(clip.start), d = parts(clip.end)
        guard !a.isEmpty, a.count == b.count, a.count == c.count, a.count == d.count else { return false }
        return !c.lexicographicallyPrecedes(a) && !b.lexicographicallyPrecedes(d)
    }
}

struct FinalCut {
    let process: NSRunningApplication
    let application: AXUIElement
    let window: AXUIElement
    let area: AXUIElement
    let projectButton: AXUIElement
    let projectName: String

    static let panelsToSkip: Set<String> = ["AXOutline","AXTable","AXLayoutArea","AXTextArea","AXBrowser"]

    init() throws {
        guard AXIsProcessTrusted() else { throw CaptionError("Enable SF Outline Quotes in Accessibility settings.") }
        guard let process = NSWorkspace.shared.frontmostApplication, finalCutIDs.contains(process.bundleIdentifier ?? "") else {
            throw CaptionError("Bring Final Cut Pro to the front and select a timeline clip.")
        }
        self.process = process
        application = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 1.5)
        let windows = application.attribute("AXWindows") as? [AXUIElement] ?? []
        // The timeline can be on a secondary display.
        for window in windows {
            guard let area = window.firstDescendant(depth:16, skipping:Self.panelsToSkip, matching:{
                $0.role == "AXLayoutArea" && $0.string("AXDescription") == "Project Timeline"
            }), let project = window.firstDescendant(depth:14, skipping:Self.panelsToSkip, matching:{
                $0.string("AXIdentifier").hasSuffix("/projectNamePopUpButton")
            }), !project.string("AXTitle").isEmpty else { continue }
            self.window = window
            self.area = area
            projectButton = project
            projectName = project.string("AXTitle")
            return
        }
        throw CaptionError("Open a project and click a speaking clip in its timeline.")
    }

    var isOpen: Bool {
        !process.isTerminated && projectButton.string("AXTitle") == projectName && area.role == "AXLayoutArea"
    }

    func checkProject() throws {
        try Task.checkCancellation()
        guard isOpen else { throw CaptionError("Project changed. Pending quotation marks are saved for when you return.") }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == process.processIdentifier else {
            throw CaptionError("Return to Final Cut to finish the pending quotation marks.")
        }
    }

    /// Let native transcription continue while an editor briefly checks another app.
    /// Revalidate the original project before making any changes when they return.
    func waitForProject() async throws {
        let deadline = Date().addingTimeInterval(600)
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != process.processIdentifier {
            try Task.checkCancellation()
            guard Date() < deadline, isOpen else {
                throw CaptionError("Pending quotation marks are saved for when you return to the project.")
            }
            try await Task.sleep(nanoseconds: 350_000_000)
        }
        try checkProject()
    }

    var selected: [AXUIElement] { area.attribute("AXSelectedChildren") as? [AXUIElement] ?? [] }

    func titles() -> [TimelineClip] {
        var result: [TimelineClip] = []
        func collect(_ parent: AXUIElement) {
            for child in parent.children {
                switch child.role {
                case "AXLayoutItem":
                    if child.string("AXDescription").hasPrefix("Title: ") { result.append(TimelineClip(child)) }
                case "AXGroup": collect(child)
                default: break
                }
            }
        }
        collect(area)
        return result
    }

    func select(_ target: AXUIElement) throws {
        try checkProject()
        _ = area.set("AXFocused", kCFBooleanTrue)
        guard area.set("AXSelectedChildren", [target] as CFArray) else {
            throw CaptionError("Final Cut could not select a title. Keep the timeline visible and try again.")
        }
    }

    func generate() throws {
        try checkProject()
        let path = ["Edit","Generate Captions","Subtitles"]
        var menu = application.element("AXMenuBar")
        var item: AXUIElement?
        for title in path {
            item = menu?.children.first { $0.string("AXTitle").trimmingCharacters(in: CharacterSet(charactersIn:"….")) == title }
            menu = item?.children.first { $0.role == "AXMenu" }
        }
        guard let item, (item.attribute("AXEnabled") as? NSNumber)?.boolValue == true, item.press() else {
            throw CaptionError("Final Cut could not generate subtitles. Click the body of one speaking clip in the timeline.")
        }
    }
}

extension FinalCut {
    var activeSheet: AXUIElement? {
        (window.attribute("AXSheets") as? [AXUIElement])?.first ?? window.children.first { $0.role == "AXSheet" }
    }

    // Checking the front window's sheet is cheap even on a long timeline. Final
    // Cut may receive its native keyboard command before a hot key registers.
    static func showsSpeechSheet(in process: NSRunningApplication) -> Bool {
        let ax = AXUIElementCreateApplication(process.processIdentifier)
        guard let window = ax.element("AXMainWindow"),
              let sheet = window.element("AXSheet") ?? (window.attribute("AXSheets") as? [AXUIElement])?.first
                ?? window.children.first(where: { $0.role == "AXSheet" }) else { return false }
        return sheet.firstDescendant(depth:3, matching:{
            $0.role == "AXStaticText" && ["Spoken Language", "Generating Captions"].contains($0.string("AXValue"))
        }) != nil
    }

    /// Recent Final Cut versions present a spoken-language sheet even for an installed speech model.
    func confirmLanguageIfShown() -> Bool {
        guard let sheet = activeSheet,
              sheet.firstDescendant(depth:3, matching:{ $0.role == "AXPopUpButton" && $0.string("AXDescription") == "Language" }) != nil,
              let button = sheet.firstDescendant(depth:3, matching:{ $0.role == "AXButton" && [$0.string("AXDescription"), $0.string("AXTitle")].contains("Generate") })
        else { return false }
        return button.press()
    }
}
