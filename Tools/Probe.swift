import AppKit

/// Development probe. Build it with the helper's sources in place of Main.swift, under the
/// helper's bundle identifier and signature, so it shares the helper's Accessibility permission.
/// Usage: open -Wngj "SF Outline Quotes.app" --args <output file> <mode> [arguments]
@main struct Probe {
    @MainActor static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 2 else { return }
        var lines = [String]()
        defer { try? lines.joined(separator: "\n").write(toFile: arguments[0], atomically: true, encoding: .utf8) }
        do {
            let fcp = try FinalCut()
            let mode = arguments[1]
            let rest = Array(arguments.dropFirst(2))
            func describe(_ item: TimelineItem) -> String { "\(item.label) [\(item.start) — \(item.end)]" }
            func info() {
                lines.append("front: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")
                lines.append("project: \(fcp.projectName)")
                lines.append("playhead: \(fcp.playhead ?? "?")")
                lines.append("undo: \(fcp.undoTitle)")
                lines.append("skimming: \(fcp.isChecked(["View", "Skimming"]))")
                lines.append("children: \(fcp.area.children.count)")
                for element in fcp.selected { lines.append("selected: " + describe(TimelineItem(element))) }
            }
            switch mode {
            case "info":
                info()
            case "items":
                // Every clip and title in the timeline, optionally filtered by a substring.
                func collect(_ parent: AXUIElement) {
                    for child in parent.children {
                        if child.role == "AXLayoutItem" {
                            let item = TimelineItem(child)
                            if rest.isEmpty || item.label.contains(rest[0]) { lines.append(describe(item)) }
                        } else if child.role == "AXGroup" { collect(child) }
                    }
                }
                collect(fcp.area)
            case "select":
                var found: AXUIElement?
                func search(_ parent: AXUIElement) {
                    for child in parent.children where found == nil {
                        if child.role == "AXLayoutItem" {
                            let item = TimelineItem(child)
                            if item.label == rest[0], rest.count < 2 || item.start == rest[1] { found = child }
                        } else if child.role == "AXGroup" { search(child) }
                    }
                }
                search(fcp.area)
                lines.append("selected: \(found.map { fcp.select([$0]) } ?? false)")
                try await Task.sleep(nanoseconds: 300_000_000)
                info()
            case "menu":
                try await fcp.choose(rest)
                try await Task.sleep(nanoseconds: 500_000_000)
                info()
            case "menus":
                // Titles under one menu path, with check marks and enabled state.
                let parent = rest.isEmpty ? fcp.application.element("AXMenuBar") : fcp.menuItem(rest)?.children.first { $0.role == "AXMenu" }
                for item in parent?.children ?? [] {
                    let enabled = (item.attribute("AXEnabled") as? NSNumber)?.boolValue == true
                    lines.append("\(item.string("AXTitle")) | mark=\(item.string("AXMenuItemMarkChar")) | key=\(item.string("AXMenuItemCmdChar")) | enabled=\(enabled)")
                }
            case "projectmenu":
                // The pop-up that names the open project also lists recent timelines.
                let button = fcp.window.firstDescendant(depth: 14, skipping: FinalCut.panelsToSkip, matching: {
                    $0.string("AXIdentifier").hasSuffix("/projectNamePopUpButton")
                })
                var actions: CFArray?
                if let button { AXUIElementCopyActionNames(button, &actions) }
                lines.append("button: \(button?.string("AXTitle") ?? "?") actions: \((actions as? [String]) ?? [])")
            case "copy":
                // Copies the named items (label, start pairs) and saves Final Cut's clipboard data, then restores the clipboard.
                var wanted = [AXUIElement]()
                func search(_ parent: AXUIElement) {
                    for child in parent.children {
                        if child.role == "AXLayoutItem" {
                            let item = TimelineItem(child)
                            for index in stride(from: 1, to: rest.count - 1, by: 2) where item.label == rest[index] && item.start == rest[index + 1] { wanted.append(child) }
                        } else if child.role == "AXGroup" { search(child) }
                    }
                }
                search(fcp.area)
                let before = fcp.selected
                let pasteboard = NSPasteboard.general
                let saved = ClipboardSnapshot(pasteboard)
                lines.append("found \(wanted.count), selected: \(fcp.select(wanted))")
                try await Task.sleep(nanoseconds: 300_000_000)
                let change = pasteboard.changeCount
                try await fcp.choose(["Edit", "Copy"])
                for _ in 0..<30 where pasteboard.changeCount == change { try await Task.sleep(nanoseconds: 100_000_000) }
                if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(finalCutClipboardType)) {
                    try data.write(to: URL(fileURLWithPath: rest[0]))
                    lines.append("saved \(data.count) bytes")
                }
                saved.restore(to: pasteboard)
                _ = fcp.select(before)
            case "service":
                // Chooses the Services command, but only while a title is selected, so the helper answers with a message and changes nothing.
                let chosen = fcp.selected.map(TimelineItem.init)
                guard chosen.count == 1, chosen[0].isTitle else { lines.append("refused: select one title first"); break }
                let item = fcp.menuItem(["Final Cut Pro", "Services", "Generate Quoted Captions"])
                lines.append("service item key: \(item?.string("AXMenuItemCmdChar") ?? "?") pressed: \(item?.press() == true)")
                for _ in 0..<6 {
                    try await Task.sleep(nanoseconds: 500_000_000)
                    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
                    let ours = windows.filter { ($0[kCGWindowOwnerName as String] as? String ?? "").contains("SF Outline") }
                    if !ours.isEmpty { lines.append("notice window: \(ours.map { "\($0[kCGWindowBounds as String] ?? "") layer \($0[kCGWindowLayer as String] ?? "")" })"); break }
                }
            case "front":
                // Brings Final Cut forward, times how long it stays unresponsive, optionally presses ⇧⌘J, then returns to the previous app.
                let previous = NSWorkspace.shared.frontmostApplication
                _ = fcp.process.activate(options: [])
                let began = Date()
                var worst = 0.0, busyUntil = 0.0
                while Date().timeIntervalSince(began) < (Double(rest.first ?? "") ?? 12) {
                    let asked = Date()
                    _ = fcp.playhead
                    let took = Date().timeIntervalSince(asked)
                    worst = max(worst, took)
                    if took > 0.5 { busyUntil = Date().timeIntervalSince(began) }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                lines.append(String(format: "front: %@ slowest reply %.2fs, last slow reply ended %.1fs after switching", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?", worst, busyUntil))
                if rest.contains("key") {
                    let source = CGEventSource(stateID: .hidSystemState)
                    for down in [true, false] {
                        let event = CGEvent(keyboardEventSource: source, virtualKey: 38, keyDown: down)
                        event?.flags = [.maskCommand, .maskShift]
                        event?.post(tap: .cghidEventTap)
                    }
                    try await Task.sleep(nanoseconds: 3_500_000_000)
                    lines.append("helper said: \(UserDefaults.standard.string(forKey: "lastStatus") ?? "?")")
                }
                if rest.contains("return") { _ = previous?.activate(options: []) }
            case "nav":
                // Step through Final Cut's timeline history, like the arrows beside the project name.
                let suffix = rest.first == "forward" ? "/timelineNavigationForwardButton" : "/timelineNavigationBackButton"
                let button = fcp.window.firstDescendant(depth: 14, skipping: FinalCut.panelsToSkip, matching: { $0.string("AXIdentifier").hasSuffix(suffix) })
                let enabled = (button?.attribute("AXEnabled") as? NSNumber)?.boolValue == true
                lines.append("enabled: \(enabled)")
                if enabled, rest.count < 2 { lines.append("pressed: \(button?.press() == true)") }
                try await Task.sleep(nanoseconds: 1_500_000_000)
                lines.append("project now: \((try? FinalCut())?.projectName ?? "?")")
            case "tree":
                func dump(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 22, lines.count < 6000 else { return }
                    let role = element.role
                    lines.append(String(repeating: " ", count: depth) + "\(role) t=\(element.string("AXTitle")) d=\(element.string("AXDescription")) v=\(String(describing: element.attribute("AXValue") ?? "" as CFString).prefix(60)) id=\(element.string("AXIdentifier"))")
                    if role == "AXLayoutArea" && !rest.contains("timeline") { return }
                    for child in element.children { dump(child, depth + 1) }
                }
                dump(fcp.window, 0)
            default:
                lines.append("unknown mode")
            }
        } catch {
            lines.append("error: \(error.localizedDescription)")
        }
    }
}
