import AppKit
import ApplicationServices

func pause(_ milliseconds: UInt64) async throws {
    try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
}

extension FinalCut {
    private var inspectorWindows: [AXUIElement] {
        application.attribute("AXWindows") as? [AXUIElement] ?? [window]
    }

    private func inspectorControl(_ description: String) -> AXUIElement? {
        for win in inspectorWindows {
            if let found = win.firstDescendant(depth:14, skipping:Self.panelsToSkip.union(["AXScrollArea"]), matching:{
                $0.role == "AXCheckBox" && $0.string("AXDescription") == description
            }) { return found }
        }
        return nil
    }

    func showInspector() throws {
        try checkProject()
        if let toggle = inspectorControl("Show or hide the Inspector"),
           (toggle.attribute("AXValue") as? NSNumber)?.boolValue == false { _ = toggle.press() }
    }

    /// The header must identify this title before its text editor can be used.
    private func field(for clip: TimelineClip) async throws -> AXUIElement {
        for _ in 0..<20 {
            try await waitForProject()
            let selection = selected
            guard selection.count == 1, CFEqual(selection[0], clip.element) else {
                throw CaptionError("The timeline selection changed. Select the title and try again.")
            }
            if let tab = inspectorControl("Text Inspector"), let header = tab.element("AXParent"),
               header.children.contains(where:{ $0.role == "AXStaticText" && $0.string("AXValue") == clip.name }) {
                if (tab.attribute("AXValue") as? NSNumber)?.boolValue == true {
                    if let panel = header.element("AXParent"),
                       let scroll = panel.firstDescendant(depth:6, matching:{
                           $0.role == "AXScrollArea" && $0.string("AXDescription") == "text"
                       }), let area = scroll.children.first(where:{ $0.role == "AXTextArea" }) { return area }
                } else { _ = tab.press() }
            }
            try await pause(100)
        }
        throw CaptionError("Could not match this title to its Text inspector. Open the Text inspector and try again.")
    }

    func quote(_ clip: TimelineClip) async throws -> Bool {
        try select(clip.element)
        try await pause(220)
        var editor = try await field(for:clip)
        var original = editor.string("AXValue")
        for _ in 0..<15 where !captionMatchesTimelineName(original, name:clip.name) {
            try await pause(100)
            editor = try await field(for:clip)
            original = editor.string("AXValue")
        }
        guard captionMatchesTimelineName(original, name:clip.name) else {
            throw CaptionError("Final Cut’s Text inspector did not load the selected caption. Select it and try again.")
        }
        let expected = quotedCaption(original)
        guard original != expected else { return false }

        try checkProject()
        guard editor.set("AXFocused", kCFBooleanTrue),
              application.element("AXFocusedUIElement").map({ CFEqual($0, editor) }) == true,
              selected.count == 1, selected.first.map({ CFEqual($0, clip.element) }) == true,
              editor.string("AXValue") == original else {
            throw CaptionError("The title or text focus changed. Select the title and try again.")
        }
        // A single text replacement makes FCP commit both ends in one Motion edit.
        // Separate writes can be lost when FCP reloads the title between keystrokes.
        var range = CFRange(location:0, length:(original as NSString).length)
        guard let value = AXValueCreate(.cfRange, &range), editor.set("AXSelectedTextRange", value),
              editor.set("AXSelectedText", expected as CFString) else {
            throw CaptionError("Final Cut could not edit this title’s text.")
        }
        try await pause(260)
        try await waitForProject()
        _ = area.set("AXFocused", kCFBooleanTrue)
        for _ in 0..<24 {
            try await pause(100)
            try await waitForProject()
            guard let current = selected.first, selected.count == 1 else { break }
            let saved = TimelineClip(current)
            if saved.start == clip.start, saved.end == clip.end, saved.isOutline,
               captionMatchesTimelineName(expected, name:saved.name),
               let reloaded = try? await field(for:saved), reloaded.string("AXValue") == expected { return true }
        }
        throw CaptionError("Final Cut did not confirm both quotation marks. Use Quote Existing Titles to retry.")
    }
}
