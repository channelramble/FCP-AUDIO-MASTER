import AppKit

/// Development probe. Build it with the helper's sources in place of Main.swift, under the
/// helper's bundle identifier and signature, so it shares the helper's Accessibility permission.
/// Usage: open -Wngj "FCP Toolkit.app" --args <output file> <mode> [arguments]
@main struct Probe {
    @MainActor static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 2 else { return }
        var lines = [String]()
        defer { try? lines.joined(separator: "\n").write(toFile: arguments[0], atomically: true, encoding: .utf8) }
        if arguments[1] == "rawtree", let process = FinalCut.running {
            // Dumps every window even when no timeline is open.
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            func dump(_ element: AXUIElement, _ depth: Int) {
                guard depth < 22, lines.count < 8000 else { return }
                let role = element.role
                lines.append(String(repeating: " ", count: depth) + "\(role) t=\(element.string("AXTitle")) d=\(element.string("AXDescription")) v=\(String(describing: element.attribute("AXValue") ?? "" as CFString).prefix(60)) id=\(element.string("AXIdentifier"))")
                if role == "AXLayoutArea" { lines.append(String(repeating: " ", count: depth + 1) + "children: \(element.children.count)"); return }
                for child in element.children { dump(child, depth + 1) }
            }
            var raw: CFTypeRef?
            let code = AXUIElementCopyAttributeValue(application, "AXWindows" as CFString, &raw)
            lines.append("pid \(process.processIdentifier) hidden=\(process.isHidden) active=\(process.isActive) AXWindows error=\(code.rawValue) count=\((raw as? [AXUIElement])?.count ?? -1) trusted=\(AXIsProcessTrusted())")
            let listed = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
            for window in listed where (window[kCGWindowOwnerPID as String] as? Int32) == process.processIdentifier {
                lines.append("cgwindow layer=\(window[kCGWindowLayer as String] ?? "") onscreen=\(window[kCGWindowIsOnscreen as String] ?? 0) bounds=\(window[kCGWindowBounds as String] ?? "")".replacingOccurrences(of: "\n", with: " "))
            }
            for window in raw as? [AXUIElement] ?? [] { dump(window, 0) }
            return
        }
        if arguments[1] == "own" {
            // The windows of the helper itself, of a test copy, and of the review window, which is a program of its own: their texts and
            // buttons. `own press <title>` presses the first button of that name, `own menu <title>` chooses the menu item whose title
            // begins so, `own row <number>` selects a row of the list. None of it needs the window to be in front.
            for process in NSWorkspace.shared.runningApplications where process.bundleIdentifier == Bundle.main.bundleIdentifier && process.processIdentifier != getpid() {
                let application = AXUIElementCreateApplication(process.processIdentifier)
                AXUIElementSetMessagingTimeout(application, 3)
                let windows = application.attribute("AXWindows") as? [AXUIElement] ?? []
                lines.append("pid \(process.processIdentifier) active=\(process.isActive) policy=\(process.activationPolicy.rawValue) windows=\(windows.count)")
                if arguments.count > 3, arguments[2] == "menu", let bar = application.element("AXMenuBar") {
                    if let item = bar.firstDescendant(depth: 5, matching: { $0.role == "AXMenuItem" && $0.string("AXTitle").hasPrefix(arguments[3]) }) { lines.append("chose “\(item.string("AXTitle"))”: \(item.press())"); return }
                }
                for window in windows {
                    if arguments.count > 3, arguments[2] == "press" {
                        if let button = window.firstDescendant(depth: 10, matching: { ["AXButton", "AXRadioButton", "AXCheckBox"].contains($0.role) && [$0.string("AXTitle"), $0.string("AXDescription")].contains(arguments[3]) }) { lines.append("pressed “\(arguments[3])”: \(button.press())"); return }
                        continue
                    }
                    if arguments.count > 3, arguments[2] == "row", let number = Int(arguments[3]) {
                        if let table = window.firstDescendant(depth: 6, matching: { $0.role == "AXTable" || $0.role == "AXOutline" }), let rows = table.attribute("AXRows") as? [AXUIElement], rows.indices.contains(number) {
                            lines.append("row \(number) of \(rows.count): \(AXUIElementSetAttributeValue(table, "AXSelectedRows" as CFString, [rows[number]] as CFArray).rawValue)")
                            return
                        }
                        continue
                    }
                    lines.append("window “\(window.string("AXTitle"))” main=\(String(describing: window.attribute("AXMain") ?? "" as CFString))")
                    func walk(_ element: AXUIElement, _ depth: Int) {
                        guard depth < 10 else { return }
                        let role = element.role
                        // Of a list the first rows, and those that are selected.
                        if role == "AXTable" || role == "AXOutline" {
                            let rows = element.attribute("AXRows") as? [AXUIElement] ?? [], chosen = element.attribute("AXSelectedRows") as? [AXUIElement] ?? []
                            for (number, row) in rows.enumerated() where number < 12 || chosen.contains(row) { lines.append("  \(chosen.contains(row) ? "→" : " ") \(number) \(row.firstDescendant(depth: 3, matching: { $0.role == "AXCell" })?.string("AXDescription") ?? "?")") }
                            return
                        }
                        if ["AXStaticText", "AXTextField", "AXButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXCell"].contains(role) {
                            lines.append("  \(role) “\(element.string("AXTitle"))” \(element.string("AXDescription")) value=\(String(describing: element.attribute("AXValue") ?? "" as CFString).prefix(120)) enabled=\(String(describing: element.attribute("AXEnabled") ?? "" as CFString))")
                        }
                        for child in element.children { walk(child, depth + 1) }
                    }
                    walk(window, 0)
                }
            }
            return
        }
        if arguments[1] == "dialog", let process = FinalCut.running {
            // Lists Final Cut's alerts and sheets with their text and buttons. With a button title, presses that button in the first one.
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var dialogs = [AXUIElement]()
            for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] {
                if window.string("AXSubrole") == "AXDialog" || window.string("AXSubrole") == "AXSystemDialog" { dialogs.append(window) }
                dialogs += window.children.filter { $0.role == "AXSheet" }
            }
            if dialogs.isEmpty { lines.append("no dialogs") }
            for (index, dialog) in dialogs.enumerated() {
                lines.append("dialog \(index): \(dialog.role) '\(dialog.string("AXTitle"))'")
                func walk(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 8 else { return }
                    let role = element.role
                    if role == "AXStaticText" || role == "AXTextField" { lines.append("  text: \(element.string("AXValue"))") }
                    if role == "AXButton" || role == "AXPopUpButton" || role == "AXCheckBox" { lines.append("  \(role): '\(element.string("AXTitle"))' value=\(String(describing: element.attribute("AXValue") ?? "" as CFString))") }
                    for child in element.children { walk(child, depth + 1) }
                }
                walk(dialog, 0)
            }
            if arguments.count > 2, arguments[2] == "close", let dialog = dialogs.first, let button = dialog.element("AXCloseButton") {
                // Closes the first one by its close button, for a window that has no button to dismiss it.
                lines.append("closed: \(button.press())")
            } else if arguments.count > 2, let dialog = dialogs.first,
               let button = dialog.firstDescendant(depth: 8, matching: { $0.role == "AXButton" && $0.string("AXTitle") == arguments[2] }) {
                lines.append("pressed \(arguments[2]): \(button.press())")
            }
            return
        }
        if arguments[1] == "confirmpaste", let process = FinalCut.running {
            // With the Paste Attributes dialog open: ticks Volume and nothing else, keeps keyframe timing, and pastes.
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            guard let dialog = (application.attribute("AXWindows") as? [AXUIElement] ?? []).first(where: { $0.string("AXTitle") == "Paste Attributes" }) else { lines.append("no Paste Attributes dialog"); return }
            var boxes = [AXUIElement](), radios = [AXUIElement](), buttons = [AXUIElement]()
            func walk(_ element: AXUIElement, _ depth: Int) {
                guard depth < 12 else { return }
                switch element.role { case "AXCheckBox": boxes.append(element); case "AXRadioButton": radios.append(element); case "AXButton": buttons.append(element); default: break }
                for child in element.children { walk(child, depth + 1) }
            }
            walk(dialog, 0)
            for box in boxes {
                let title = box.string("AXTitle")
                guard title != "Video Attributes", title != "Audio Attributes" else { continue }
                let on = (box.attribute("AXValue") as? NSNumber)?.intValue == 1
                if on != (title == "Volume") { _ = box.press(); try? await Task.sleep(nanoseconds: 150_000_000) }
            }
            if let maintain = radios.first(where: { $0.string("AXTitle") == "Maintain" }), (maintain.attribute("AXValue") as? NSNumber)?.intValue != 1 { _ = maintain.press() }
            try? await Task.sleep(nanoseconds: 200_000_000)
            lines.append("ticked: \(boxes.filter { ($0.attribute("AXValue") as? NSNumber)?.intValue == 1 }.map { $0.string("AXTitle") }) timing: \(radios.filter { ($0.attribute("AXValue") as? NSNumber)?.intValue == 1 }.map { $0.string("AXTitle") })")
            let ticked = boxes.filter { ($0.attribute("AXValue") as? NSNumber)?.intValue == 1 }.map { $0.string("AXTitle") }
            guard ticked == ["Volume"] else { lines.append("not as wanted, left open"); return }
            if arguments.contains("cancel") { lines.append("cancelled: \(buttons.first { $0.string("AXTitle") == "Cancel" }?.press() == true)"); return }
            lines.append("pasted: \(buttons.first { $0.string("AXTitle") == "Paste" }?.press() == true)")
            return
        }
        if arguments[1] == "openproject", arguments.count > 2, let process = FinalCut.running {
            // Opens a project from the browser by double-clicking its thumbnail, then reports what the timeline shows.
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var group: AXUIElement?
            for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] where group == nil {
                group = window.firstDescendant(depth: 20, skipping: ["AXLayoutArea", "AXOutline", "AXTextArea"], matching: {
                    $0.role == "AXGroup" && $0.string("AXDescription") == arguments[2]
                })
            }
            guard let group, let image = group.children.first(where: { $0.role == "AXImage" }) else { lines.append("project not shown in the browser"); return }
            var names: CFArray?
            AXUIElementCopyActionNames(image, &names)
            lines.append("image actions: \((names as? [String]) ?? [])")
            var point = CGPoint.zero, size = CGSize.zero
            if let position = image.attribute("AXPosition"), let extent = image.attribute("AXSize") {
                AXValueGetValue(position as! AXValue, .cgPoint, &point)
                AXValueGetValue(extent as! AXValue, .cgSize, &size)
            }
            lines.append("thumbnail at \(point) size \(size)")
            if arguments.contains("click"), size.width > 4 {
                let centre = CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
                let source = CGEventSource(stateID: .hidSystemState)
                for count in 1...2 {
                    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: centre, mouseButton: .left)
                        event?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                        event?.post(tap: .cghidEventTap)
                    }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
            lines.append("timeline shows: \((try? FinalCut())?.projectName ?? "?")")
            return
        }
        if arguments[1] == "slowtree", let fcp = try? FinalCut() {
            // Times a full walk of each branch near the top of the window, to find what makes searches slow.
            func walk(_ element: AXUIElement, _ depth: Int) -> Int {
                guard depth < 20 else { return 1 }
                let role = element.role
                if FinalCut.panelsToSkip.contains(role) { return 1 }
                return 1 + element.children.reduce(0) { $0 + walk($1, depth + 1) }
            }
            func report(_ element: AXUIElement, _ path: String, _ level: Int) {
                let began = Date()
                let count = walk(element, 0)
                let took = Date().timeIntervalSince(began)
                lines.append(String(format: "%@ %@ d=%@ id=%@: %d elements, %.2fs", path, element.role, element.string("AXDescription"), element.string("AXIdentifier"), count, took))
                if took > 2, level < 7 { for (index, child) in element.children.enumerated() { report(child, path + ".\(index)", level + 1) } }
            }
            report(fcp.window, "w", 0)
            return
        }
        if ["appmenus", "appmenu", "frontopenany", "frontdup"].contains(arguments[1]), let process = FinalCut.running {
            // Menu commands and opening a project when no project is open, so there is no timeline to hold on to.
            //   appmenus <menu> [submenu …]        lists the items under a menu path
            //   appmenu <menu> [submenu …] <item>  chooses one
            //   frontopenany <project>             opens a project shown in the browser, with Final Cut in front for a moment
            //   frontdup <project> <new name>      duplicates a project shown in the browser under a new name, the same way
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 4)
            func menu(_ path: [String]) -> AXUIElement? {
                var current = application.element("AXMenuBar")
                for title in path {
                    let items = (current?.role == "AXMenuBar" ? current?.children : current?.children.first { $0.role == "AXMenu" }?.children) ?? []
                    current = items.first { $0.string("AXTitle") == title }
                    if current == nil { return nil }
                }
                return current
            }
            if arguments[1] == "appmenus" {
                let parent = menu(Array(arguments.dropFirst(2)))
                for item in parent?.children.first(where: { $0.role == "AXMenu" })?.children ?? [] where !item.string("AXTitle").isEmpty {
                    let key = item.string("AXMenuItemCmdChar"), held = (item.attribute("AXMenuItemCmdModifiers") as? NSNumber)?.intValue ?? 0
                    // Apple's numbers: 1 shift, 2 option, 4 control, 8 without command.
                    lines.append("\(item.string("AXTitle")) | mark=\(item.string("AXMenuItemMarkChar")) | enabled=\((item.attribute("AXEnabled") as? NSNumber)?.boolValue ?? false)\(key.isEmpty ? "" : " | key=\(key) \(held)")")
                }
                return
            }
            if arguments[1] == "appmenu" {
                guard let item = menu(Array(arguments.dropFirst(2))) else { lines.append("no such menu item"); return }
                guard (item.attribute("AXEnabled") as? NSNumber)?.boolValue == true else { lines.append("disabled"); return }
                lines.append("chose \(arguments.dropFirst(2).joined(separator: " > ")): \(item.press())")
                return
            }
            guard arguments.count > 2 else { return }
            var group: AXUIElement?
            for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] where group == nil {
                group = window.firstDescendant(depth: 20, skipping: ["AXLayoutArea", "AXOutline", "AXTextArea"], matching: { $0.role == "AXGroup" && $0.string("AXDescription") == arguments[2] })
            }
            guard let group, let parent = group.element("AXParent") else { lines.append("\(arguments[2]) is not shown in the browser"); return }
            let previous = NSWorkspace.shared.frontmostApplication
            _ = process.activate(options: [])
            try? await Task.sleep(nanoseconds: 900_000_000)
            _ = parent.set("AXFocused", kCFBooleanTrue)
            _ = parent.set("AXSelectedChildren", [group] as CFArray)
            try? await Task.sleep(nanoseconds: 500_000_000)
            if arguments[1] == "frontdup" {
                defer { _ = previous?.activate(options: []) }
                guard arguments.count > 3 else { lines.append("no new name"); return }
                let already = parent.children.contains { $0.string("AXDescription") == arguments[3] }
                guard !already else { lines.append("\(arguments[3]) exists already"); return }
                guard let item = menu(["Edit", "Duplicate Project As…"]), (item.attribute("AXEnabled") as? NSNumber)?.boolValue == true else { lines.append("Duplicate Project As… is not offered"); return }
                lines.append("chose Edit > Duplicate Project As…: \(item.press())")
                var sheet: AXUIElement?
                for _ in 0..<20 where sheet == nil {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] where sheet == nil {
                        if window.string("AXSubrole") == "AXDialog" { sheet = window } else { sheet = window.children.first { $0.role == "AXSheet" } }
                    }
                }
                guard let sheet else { lines.append("no sheet came up"); return }
                var fields = [AXUIElement](), buttons = [AXUIElement]()
                func walk(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 10 else { return }
                    if element.role == "AXTextField" { fields.append(element) }
                    if element.role == "AXButton" { buttons.append(element) }
                    for child in element.children { walk(child, depth + 1) }
                }
                walk(sheet, 0)
                lines.append("fields: \(fields.map { $0.string("AXValue") }) buttons: \(buttons.map { $0.string("AXTitle") })")
                guard let name = fields.first(where: { $0.string("AXValue").hasPrefix(arguments[2]) }), let ok = buttons.first(where: { $0.string("AXTitle") == "OK" }) else {
                    lines.append("sheet not as expected, cancelled: \(buttons.first { $0.string("AXTitle") == "Cancel" }?.press() == true)"); return
                }
                _ = name.set("AXFocused", kCFBooleanTrue)
                lines.append("name set: \(name.set("AXValue", arguments[3] as CFString)), now \(name.string("AXValue"))")
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard name.string("AXValue") == arguments[3] else { lines.append("name did not take, cancelled: \(buttons.first { $0.string("AXTitle") == "Cancel" }?.press() == true)"); return }
                lines.append("pressed OK: \(ok.press())")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                lines.append("in the browser now: \(parent.children.map { $0.string("AXDescription") }.filter { $0 == arguments[2] || $0 == arguments[3] })")
                return
            }
            if let item = menu(["Clip", "Open Clip"]), (item.attribute("AXEnabled") as? NSNumber)?.boolValue == true { lines.append("chose Clip > Open Clip: \(item.press())") } else { lines.append("Open Clip is not offered") }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            _ = previous?.activate(options: [])
            lines.append("timeline shows: \((try? FinalCut())?.projectName ?? "none"), front again: \(previous?.bundleIdentifier ?? "?")")
            return
        }
        if arguments[1] == "shallow", let process = FinalCut.running {
            // The top of Final Cut's window tree, a few levels deep, with how many children each element has and how long
            // it took to say so. For finding which part of the window is slow to answer.
            let depthLimit = arguments.count > 2 ? Int(arguments[2]) ?? 4 : 4
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 4)
            let began = Date()
            func walk(_ element: AXUIElement, _ depth: Int) {
                guard depth <= depthLimit, Date().timeIntervalSince(began) < 25, lines.count < 400 else { return }
                let start = Date()
                let children = element.children
                let took = Date().timeIntervalSince(start)
                lines.append("\(String(repeating: "  ", count: depth))\(element.role) '\(element.string("AXDescription").prefix(30))' '\(element.string("AXTitle").prefix(24))' children \(children.count)\(element.role == "AXCheckBox" ? " value \((element.attribute("AXValue") as? NSNumber)?.intValue ?? -1)" : "")\(took > 0.2 ? String(format: " (%.1f s)", took) : "")")
                if children.count > 60 { return }
                for child in children { walk(child, depth + 1) }
            }
            for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] { walk(window, 0) }
            lines.append(String(format: "# %.1f s", Date().timeIntervalSince(began)))
            return
        }
        if arguments[1] == "appbutton", arguments.count > 2 {
            // Reads, and with a button title presses, a dialog of another app: appbutton <app name> [button]. A radio
            // button's title chooses it, and "type:<text>" fills the text fields. For the helper's own screens.
            for app in NSWorkspace.shared.runningApplications where (app.localizedName ?? "") == arguments[2] {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 3)
                for window in element.attribute("AXWindows") as? [AXUIElement] ?? [] {
                    var pressed = false
                    func walk(_ item: AXUIElement, _ depth: Int) {
                        guard depth < 8 else { return }
                        let role = item.role
                        if role == "AXStaticText" || role == "AXTextField" { lines.append("\(role): \((item.attribute("AXValue") as? String) ?? "")") }
                        if role == "AXRadioButton" {
                            lines.append("radio: \(item.string("AXTitle")) = \((item.attribute("AXValue") as? NSNumber)?.intValue ?? -1)")
                            if arguments.count > 3, item.string("AXTitle") == arguments[3] { lines.append("chose \(arguments[3]): \(item.press())") }
                        }
                        if role == "AXTextField", arguments.count > 3, arguments[3].hasPrefix("type:") {
                            _ = item.set("AXFocused", kCFBooleanTrue)
                            lines.append("typed: \(item.set("AXValue", String(arguments[3].dropFirst(5)) as CFString))")
                        }
                        if role == "AXButton" {
                            lines.append("button: \(item.string("AXTitle"))")
                            if arguments.count > 3, item.string("AXTitle") == arguments[3], !pressed { pressed = item.press(); lines.append("pressed \(arguments[3]): \(pressed)") }
                        }
                        for child in item.children { walk(child, depth + 1) }
                    }
                    walk(window, 0)
                }
            }
            if lines.isEmpty { lines.append("no window") }
            return
        }
        if arguments[1] == "closewindow", arguments.count > 3 {
            // Closes one window of another app by its title: closewindow <app name> <window title>. For the player window
            // an export opens, when the player was already running and must not be quit.
            for app in NSWorkspace.shared.runningApplications where (app.localizedName ?? "") == arguments[2] {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 3)
                for window in element.attribute("AXWindows") as? [AXUIElement] ?? [] where window.string("AXTitle") == arguments[3] {
                    lines.append("closed \(arguments[3]): \(window.element("AXCloseButton")?.press() == true)")
                }
            }
            if lines.isEmpty { lines.append("no such window") }
            return
        }
        if arguments[1] == "windows" {
            // Read-only: for each named app, report its windows and whether macOS lets their position be changed.
            for name in arguments.dropFirst(2) {
                for app in NSWorkspace.shared.runningApplications where (app.localizedName ?? "").contains(name) {
                    let element = AXUIElementCreateApplication(app.processIdentifier)
                    AXUIElementSetMessagingTimeout(element, 2)
                    let windows = element.attribute("AXWindows") as? [AXUIElement] ?? []
                    for window in windows {
                        var settable = DarwinBoolean(false)
                        let code = AXUIElementIsAttributeSettable(window, "AXPosition" as CFString, &settable)
                        var point = CGPoint.zero
                        if let position = window.attribute("AXPosition") { AXValueGetValue(position as! AXValue, .cgPoint, &point) }
                        lines.append("\(app.localizedName ?? "?") pid \(app.processIdentifier): '\(window.string("AXTitle").prefix(40))' role \(window.role)/\(window.string("AXSubrole")) at \(point) movable=\(settable.boolValue) (\(code.rawValue)) fullscreen=\(String(describing: window.attribute("AXFullScreen"))) minimized=\(String(describing: window.attribute("AXMinimized")))")
                    }
                    if windows.isEmpty { lines.append("\(app.localizedName ?? "?") pid \(app.processIdentifier): no windows reported") }
                }
            }
            return
        }
        if arguments[1] == "nudgewindow" {
            // Moves the named app's first window 1 point right through accessibility, reads it back, then puts it back.
            for app in NSWorkspace.shared.runningApplications where (app.localizedName ?? "") == arguments[2] {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                guard let window = (element.attribute("AXWindows") as? [AXUIElement])?.first(where: { $0.string("AXTitle").contains(arguments.count > 3 ? arguments[3] : "") }) else { continue }
                var start = CGPoint.zero
                if let position = window.attribute("AXPosition") { AXValueGetValue(position as! AXValue, .cgPoint, &start) }
                var moved = CGPoint(x: start.x + 1, y: start.y)
                let set = AXUIElementSetAttributeValue(window, "AXPosition" as CFString, AXValueCreate(.cgPoint, &moved)!)
                Thread.sleep(forTimeInterval: 0.3)
                var after = CGPoint.zero
                if let position = window.attribute("AXPosition") { AXValueGetValue(position as! AXValue, .cgPoint, &after) }
                var back = start
                _ = AXUIElementSetAttributeValue(window, "AXPosition" as CFString, AXValueCreate(.cgPoint, &back)!)
                Thread.sleep(forTimeInterval: 0.3)
                var final = CGPoint.zero
                if let position = window.attribute("AXPosition") { AXValueGetValue(position as! AXValue, .cgPoint, &final) }
                lines.append("\(arguments[2]) '\(window.string("AXTitle").prefix(30))': start \(start) set=\(set.rawValue) after \(after) restored \(final)")
                break
            }
            return
        }
        if arguments[1] == "browseritem", arguments.count > 2, let process = FinalCut.running {
            // Finds a named item in the browser and reports what accessibility offers for it. With "select" or "action:<name>" it acts.
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var group: AXUIElement?
            for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] where group == nil {
                group = window.firstDescendant(depth: 20, skipping: ["AXLayoutArea", "AXOutline", "AXTextArea"], matching: { $0.role == "AXGroup" && $0.string("AXDescription") == arguments[2] })
            }
            guard let group else { lines.append("not shown in the browser"); return }
            func describe(_ element: AXUIElement, _ label: String) {
                var names: CFArray?
                AXUIElementCopyActionNames(element, &names)
                var attributes: CFArray?
                AXUIElementCopyAttributeNames(element, &attributes)
                lines.append("\(label): role \(element.role) actions \(((names as? [String]) ?? []).map { $0.replacingOccurrences(of: "\n", with: " ") }) attributes \((attributes as? [String]) ?? [])")
            }
            describe(group, "group")
            for child in group.children { describe(child, "child \(child.role) '\(child.string("AXTitle"))'") }
            if let parent = group.element("AXParent") { describe(parent, "parent") }
            for argument in arguments.dropFirst(3) {
                if argument == "select" {
                    lines.append("AXSelected set: \(group.set("AXSelected", kCFBooleanTrue))")
                    if let parent = group.element("AXParent") { lines.append("parent AXSelectedChildren set: \(parent.set("AXSelectedChildren", [group] as CFArray))") }
                    if let parent = group.element("AXParent") { _ = parent.set("AXFocused", kCFBooleanTrue) }
                } else if argument == "none" {
                    // Clears the browser's selection.
                    if let parent = group.element("AXParent") {
                        lines.append("selected before: \((parent.attribute("AXSelectedChildren") as? [AXUIElement] ?? []).map { $0.string("AXDescription") })")
                        lines.append("cleared: \(parent.set("AXSelectedChildren", [] as CFArray))")
                    }
                } else if argument.hasPrefix("action:") {
                    let wanted = String(argument.dropFirst(7))
                    for element in [group] + group.children {
                        var names: CFArray?
                        AXUIElementCopyActionNames(element, &names)
                        if let action = ((names as? [String]) ?? []).first(where: { $0.contains(wanted) }) {
                            lines.append("performed \(wanted) on \(element.role): \(AXUIElementPerformAction(element, action as CFString).rawValue)")
                            break
                        }
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            lines.append("timeline shows: \((try? FinalCut())?.projectName ?? "none")")
            return
        }
        if arguments[1] == "frontclose", arguments.count > 2, let process = FinalCut.running {
            // Closes the named library: frontclose <library>. File › Close Library names the library of the active pane,
            // and the sidebar only becomes the active pane while Final Cut is in front. So Final Cut comes forward for a
            // moment. The command is chosen only when its title names this library and no other.
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var outline: AXUIElement?
            for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] where outline == nil {
                outline = window.firstDescendant(depth: 16, skipping: ["AXLayoutArea", "AXTextArea", "AXGrid"], matching: { $0.role == "AXOutline" && $0.string("AXDescription").hasPrefix("Event media sid") })
            }
            guard let outline else { lines.append("no sidebar"); return }
            func name(_ row: AXUIElement) -> String { row.firstDescendant(depth: 3, matching: { $0.role == "AXTextField" })?.string("AXValue") ?? "" }
            guard let row = outline.children.first(where: { $0.role == "AXRow" && name($0) == arguments[2] }) else { lines.append("no such library in the sidebar"); return }
            let previous = NSWorkspace.shared.frontmostApplication
            _ = process.activate(options: [])
            try? await Task.sleep(nanoseconds: 900_000_000)
            _ = outline.set("AXSelectedRows", [row] as CFArray)
            _ = outline.set("AXFocused", kCFBooleanTrue)
            try? await Task.sleep(nanoseconds: 800_000_000)
            let title = "Close Library “\(arguments[2])”"
            let menus = application.element("AXMenuBar")?.children ?? []
            let file = menus.first { $0.string("AXTitle") == "File" }?.children.first
            if let item = file?.children.first(where: { $0.string("AXTitle") == title }) {
                lines.append("chose \(title): \(item.press())")
            } else {
                lines.append("not chosen: the menu reads \(file?.children.map { $0.string("AXTitle") }.filter { $0.hasPrefix("Close Library") } ?? [])")
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            _ = previous?.activate(options: [])
            lines.append("front again: \(previous?.bundleIdentifier ?? "?")")
            return
        }
        if arguments[1] == "sidebar", arguments.count > 2, let process = FinalCut.running {
            // Selects the n-th row with the given name in the library sidebar, and reports which row was selected before.
            let application = AXUIElementCreateApplication(process.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 3)
            var outline: AXUIElement?
            for window in application.attribute("AXWindows") as? [AXUIElement] ?? [] where outline == nil {
                outline = window.firstDescendant(depth: 16, skipping: ["AXLayoutArea", "AXTextArea", "AXGrid"], matching: { $0.role == "AXOutline" && $0.string("AXDescription") == "Event media sidebar" })
            }
            guard let outline else { lines.append("no sidebar"); return }
            func name(_ row: AXUIElement) -> String { row.firstDescendant(depth: 3, matching: { $0.role == "AXTextField" })?.string("AXValue") ?? "" }
            let rows = outline.children.filter { $0.role == "AXRow" }
            let selected = (outline.attribute("AXSelectedRows") as? [AXUIElement]) ?? []
            lines.append("was selected: \(selected.map(name))")
            // "?" lists every row, with whether it can be opened to show what is inside it.
            if arguments[2] == "?" {
                for row in rows { lines.append("\(name(row)) | disclosed=\((row.attribute("AXDisclosing") as? NSNumber)?.intValue ?? -1) level=\((row.attribute("AXDisclosureLevel") as? NSNumber)?.intValue ?? -1)") }
                return
            }
            // "open:<name>" opens a library's row so its events show.
            if arguments[2].hasPrefix("open:"), let row = rows.first(where: { name($0) == String(arguments[2].dropFirst(5)) }) {
                lines.append("disclosing set: \(row.set("AXDisclosing", kCFBooleanTrue))")
                return
            }
            let matches = rows.filter { name($0) == arguments[2] }
            let index = arguments.count > 3 ? (Int(arguments[3]) ?? 0) : 0
            guard index < matches.count else { lines.append("no such row (\(matches.count) matches)"); return }
            lines.append("set: \(outline.set("AXSelectedRows", [matches[index]] as CFArray))")
            // With "focus", the sidebar also takes the keyboard, so File › Close Library names the selected library.
            if arguments.contains("focus") { lines.append("focused: \(outline.set("AXFocused", kCFBooleanTrue))") }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            lines.append("now selected: \(((outline.attribute("AXSelectedRows") as? [AXUIElement]) ?? []).map(name))")
            return
        }
        if arguments[1] == "timing" {
            var mark = Date()
            func lap(_ name: String) { lines.append(String(format: "%@: %.2fs", name, Date().timeIntervalSince(mark))); mark = Date() }
            guard let fcp = try? FinalCut() else { lines.append("no timeline"); return }
            lap("find window and timeline")
            _ = fcp.selected; lap("selection")
            let children = fcp.area.children; lap("timeline children (\(children.count))")
            _ = children.prefix(200).map { $0.string("AXDescription") }; lap("200 descriptions")
            _ = fcp.playhead; lap("playhead")
            let quick = fcp.window.firstDescendant(depth: 18, skipping: FinalCut.panelsToSkip.union(["AXScrollArea"]), matching: { $0.string("AXDescription") == "Timecode LCD" })
            lap("playhead skipping scroll areas (\(quick?.string("AXValue") ?? "not found"))")
            var chain = [String](); var up = quick
            while let current = up, chain.count < 12 { chain.append(current.role + "/" + current.string("AXIdentifier")); up = current.element("AXParent") }
            lines.append("lcd chain: \(chain)")
            _ = fcp.undoTitle; lap("undo title")
            _ = fcp.isChecked(["View", "Skimming"]); lap("menu check")
            _ = fcp.menuItem(["Modify", "Adjust Volume", "Up (+1 dB)"]); lap("menu item")
            return
        }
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
            case "step":
                // Moves the playhead forward by a number of frames, one frame at a time, on one named project.
                guard rest.count == 2, fcp.projectName == rest[0], let count = Int(rest[1]) else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                for _ in 0..<count { try await fcp.choose(["Mark", "Next", "Frame"]) }
                try await Task.sleep(nanoseconds: 500_000_000)
                lines.append("playhead: \(fcp.playhead ?? "?")")
            case "focus":
                // Hands the keyboard to the timeline, as a click in it would, without selecting anything.
                lines.append("focused: \(fcp.area.set("AXFocused", kCFBooleanTrue))")
                try await Task.sleep(nanoseconds: 700_000_000)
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
            case "frontopen":
                // Opens a project shown in the browser: frontopen <project in the timeline now> <project to open>.
                // Clip › Open Clip acts on the browser only when the browser is the active pane, and a pane only becomes
                // active while Final Cut is in front. So Final Cut comes forward for a moment and the other app is put back.
                guard rest.count == 2, fcp.projectName == rest[0] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                var group: AXUIElement?
                for window in fcp.application.attribute("AXWindows") as? [AXUIElement] ?? [] where group == nil {
                    group = window.firstDescendant(depth: 20, skipping: ["AXLayoutArea", "AXOutline", "AXTextArea"], matching: { $0.role == "AXGroup" && $0.string("AXDescription") == rest[1] })
                }
                guard let group, let parent = group.element("AXParent") else { lines.append("\(rest[1]) is not shown in the browser"); break }
                let previous = NSWorkspace.shared.frontmostApplication
                _ = fcp.process.activate(options: [])
                try await Task.sleep(nanoseconds: 900_000_000)
                _ = parent.set("AXFocused", kCFBooleanTrue)
                _ = parent.set("AXSelectedChildren", [group] as CFArray)
                try await Task.sleep(nanoseconds: 500_000_000)
                do { try await fcp.choose(["Clip", "Open Clip"]) } catch { lines.append("error: \(error.localizedDescription)") }
                try await Task.sleep(nanoseconds: 2_000_000_000)
                _ = previous?.activate(options: [])
                lines.append("timeline shows: \((try? FinalCut())?.projectName ?? "none"), front again: \(previous?.bundleIdentifier ?? "?")")
            case "frontmenu":
                // Chooses a menu command that Final Cut only offers while it is the app in front, such as File › Share.
                // Final Cut is brought forward for a moment and the app that was in front is put back.
                guard rest.count > 1, fcp.projectName == rest[0] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                let previous = NSWorkspace.shared.frontmostApplication
                _ = fcp.process.activate(options: [])
                try await Task.sleep(nanoseconds: 900_000_000)
                _ = fcp.area.set("AXFocused", kCFBooleanTrue)
                do {
                    try await fcp.choose(Array(rest.dropFirst()))
                    lines.append("chose \(rest.dropFirst().joined(separator: " > "))")
                } catch { lines.append("error: \(error.localizedDescription)") }
                try await Task.sleep(nanoseconds: 1_500_000_000)
                _ = previous?.activate(options: [])
                lines.append("front again: \(previous?.bundleIdentifier ?? "?")")
            case "boxes":
                // Selects the named clip and lists the check boxes of the Audio inspector with their state.
                // Opens the inspector and its Audio tab for the look, and closes or switches back afterwards.
                var found: AXUIElement?
                func look(_ parent: AXUIElement) {
                    for child in parent.children where found == nil {
                        if child.role == "AXLayoutItem" { if TimelineItem(child).label == rest[0] { found = child } }
                        else if child.role == "AXGroup" { look(child) }
                    }
                }
                look(fcp.area)
                guard let found, fcp.select([found]) else { lines.append("could not select \(rest[0])"); break }
                try await Task.sleep(nanoseconds: 400_000_000)
                let quick = FinalCut.panelsToSkip.union(["AXScrollArea"])
                func first(_ match: (AXUIElement) -> Bool) -> AXUIElement? { fcp.window.firstDescendant(depth: 18, skipping: quick, matching: match) }
                let toggle = first { $0.role == "AXCheckBox" && $0.string("AXDescription") == "Show or hide the Inspector" }
                let wasOpen = (toggle?.attribute("AXValue") as? NSNumber)?.boolValue ?? true
                if !wasOpen { _ = toggle?.press(); try await Task.sleep(nanoseconds: 800_000_000) }
                let tab = first { $0.role == "AXCheckBox" && $0.string("AXDescription") == "Audio Inspector" }
                let earlier = tab?.element("AXParent")?.children.first {
                    $0.role == "AXCheckBox" && $0.string("AXDescription").hasSuffix("Inspector") && ($0.attribute("AXValue") as? NSNumber)?.boolValue == true
                }
                if let tab, (tab.attribute("AXValue") as? NSNumber)?.boolValue == false { _ = tab.press(); try await Task.sleep(nanoseconds: 700_000_000) }
                if let inspector = first({ $0.role == "AXScrollArea" && $0.string("AXDescription") == "inspector" }) {
                    /// The number or the words in a slider or a field.
                    func shown(_ element: AXUIElement) -> String {
                        guard ["AXSlider", "AXTextField", "AXPopUpButton"].contains(element.role), let value = element.attribute("AXValue") else { return "" }
                        return " = \(value)"
                    }
                    func list(_ element: AXUIElement, _ depth: Int) {
                        guard depth < 14 else { return }
                        if element.role == "AXCheckBox" { lines.append("\(element.string("AXDescription")) = \((element.attribute("AXValue") as? NSNumber)?.intValue ?? -1)") }
                        else if rest.count > 1, rest[1] == "all", !element.string("AXDescription").isEmpty { lines.append("\(String(repeating: " ", count: depth))\(element.role) \(element.string("AXDescription"))\(shown(element))") }
                        for child in element.children { list(child, depth + 1) }
                    }
                    // Where the volume slider is, seen from the window and from the inspector's parents.
                    if let slider = fcp.window.firstDescendant(depth: 24, skipping: FinalCut.panelsToSkip, matching: { $0.string("AXDescription") == "volume slider" }) {
                        var chain = [String](), up: AXUIElement? = slider
                        while let now = up, chain.count < 12 { chain.append("\(now.role)[\(now.string("AXDescription"))]"); up = now.element("AXParent") }
                        lines.append("volume slider: " + chain.joined(separator: " < "))
                        if let around = slider.element("AXParent")?.element("AXParent") {
                            for item in [around] + (around.element("AXParent").map { [$0] } ?? []) {
                                var seen = 0
                                func fields(_ element: AXUIElement, _ depth: Int) {
                                    guard depth < 6, seen < 12 else { return }
                                    if !shown(element).isEmpty { seen += 1; lines.append("  volume area: \(element.role) \(element.string("AXDescription"))\(shown(element))") }
                                    for child in element.children { fields(child, depth + 1) }
                                }
                                fields(item, 0)
                                if seen > 0 { break }
                            }
                        }
                    } else { lines.append("volume slider: not in the window") }
                    var parents = [inspector]
                    while parents.count < 5, let up = parents.last?.element("AXParent"), up.role != "AXWindow" { parents.append(up) }
                    lines.append("inspector parents: " + parents.map { "\($0.role)[\($0.string("AXDescription"))] \($0.children.count)" }.joined(separator: " < "))
                    let bar = inspector.element("AXVerticalScrollBar")
                    lines.append("inspector scroll: \((bar?.attribute("AXValue") as? NSNumber)?.doubleValue ?? -1)")
                    if rest.count > 2, rest[1] == "scroll", let value = Double(rest[2]) {
                        _ = bar?.set("AXValue", value as CFNumber)
                        try await Task.sleep(nanoseconds: 500_000_000)
                        lines.append("scrolled to \((bar?.attribute("AXValue") as? NSNumber)?.doubleValue ?? -1)")
                    }
                    list(inspector, 0)
                    // A second argument names a check box to press.
                    if rest.count > 1, let box = inspector.firstDescendant(depth: 14, matching: { $0.role == "AXCheckBox" && $0.string("AXDescription") == rest[1] }) {
                        _ = box.press()
                        try await Task.sleep(nanoseconds: 600_000_000)
                        let now = inspector.firstDescendant(depth: 14, matching: { $0.role == "AXCheckBox" && $0.string("AXDescription") == rest[1] })
                        lines.append("pressed \(rest[1]): now \((now?.attribute("AXValue") as? NSNumber)?.intValue ?? -1)")
                    }
                } else { lines.append("no inspector") }
                if let earlier, earlier.string("AXDescription") != "Audio Inspector" { _ = earlier.press(); try await Task.sleep(nanoseconds: 300_000_000) }
                if !wasOpen { _ = toggle?.press() }
            case "isomap":
                // How Final Cut stores a Voice Isolation Amount: isomap <project> <clip label>. Moves the Amount slider of
                // one clip that has Voice Isolation on through its travel, and for each stop notes the Amount the
                // inspector shows and the mix the copied clip holds. Puts the slider, selection and clipboard back.
                guard rest.count > 1, fcp.projectName == rest[0] else { lines.append("not on \(rest.first ?? "?"): \(fcp.projectName)"); break }
                var found: AXUIElement?
                func look(_ parent: AXUIElement) {
                    for child in parent.children where found == nil {
                        if child.role == "AXLayoutItem" { if TimelineItem(child).label == rest[1] { found = child } }
                        else if child.role == "AXGroup" { look(child) }
                    }
                }
                look(fcp.area)
                let before = fcp.selected
                guard let found, fcp.select([found]) else { lines.append("could not select \(rest[1])"); break }
                try await Task.sleep(nanoseconds: 700_000_000)
                guard let inspector = fcp.window.firstDescendant(depth: 18, skipping: FinalCut.panelsToSkip.union(["AXScrollArea"]), matching: { $0.role == "AXScrollArea" && $0.string("AXDescription") == "inspector" }) else { lines.append("no inspector"); break }
                func after(_ wanted: String) -> AXUIElement? {
                    var seen = false, hit: AXUIElement?
                    func walk(_ element: AXUIElement, _ depth: Int) {
                        guard depth < 14, hit == nil else { return }
                        let description = element.string("AXDescription")
                        if description == "voice isolation check box" { seen = true }
                        else if seen, description == wanted { hit = element; return }
                        else if seen, description.hasSuffix("check box") { seen = false }
                        for child in element.children { walk(child, depth + 1) }
                    }
                    walk(inspector, 0)
                    return hit
                }
                guard let slider = after("amount slider") else { lines.append("no Voice Isolation amount slider"); break }
                let low = (slider.attribute("AXMinValue") as? NSNumber)?.doubleValue ?? 0, high = (slider.attribute("AXMaxValue") as? NSNumber)?.doubleValue ?? 1
                let start = (slider.attribute("AXValue") as? NSNumber)?.doubleValue ?? 0
                lines.append("slider \(low) to \(high), at \(start), shows \(after("amount scrubber")?.attribute("AXValue") as? String ?? "?")")
                let pasteboard = NSPasteboard.general
                let saved = ClipboardSnapshot(pasteboard)
                func stored() async throws -> String {
                    let change = pasteboard.changeCount
                    try await fcp.choose(["Edit", "Copy"])
                    for _ in 0..<30 where pasteboard.changeCount == change { try await Task.sleep(nanoseconds: 100_000_000) }
                    guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(finalCutClipboardType)),
                          let mark = data.range(of: Data("<parameter name=\"Wet/Dry Mix\"".utf8)),
                          let key = data.range(of: Data(" value=\"".utf8), in: mark.upperBound..<data.count),
                          let end = data.range(of: Data("\"".utf8), in: key.upperBound..<data.count) else { return "?" }
                    return String(data: data[key.upperBound..<end.lowerBound], encoding: .utf8) ?? "?"
                }
                lines.append("slider\tshown\tstored")
                for step in [0.0, 0.05, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0] {
                    guard fcp.projectName == rest[0], after("amount slider")?.set("AXValue", (low + (high - low) * step) as CFNumber) == true else { lines.append("stopped at \(step)"); break }
                    try await Task.sleep(nanoseconds: 350_000_000)
                    let shown = after("amount scrubber")?.attribute("AXValue")
                    lines.append("\(step)\t\((shown as? String) ?? (shown as? NSNumber)?.stringValue ?? "?")\t\(try await stored())")
                }
                _ = after("amount slider")?.set("AXValue", start as CFNumber)
                try await Task.sleep(nanoseconds: 350_000_000)
                lines.append("back at \(after("amount scrubber")?.attribute("AXValue") as? String ?? "?"), stored \(try await stored())")
                saved.restore(to: pasteboard)
                _ = fcp.select(before)
            case "inspector":
                // What the inspector is showing: its tabs and the first texts in it.
                let quick = FinalCut.panelsToSkip.union(["AXScrollArea"])
                guard let tab = fcp.window.firstDescendant(depth: 18, skipping: quick, matching: { $0.role == "AXCheckBox" && $0.string("AXDescription").hasSuffix(" Inspector") }) else { lines.append("no inspector tabs"); break }
                var top = tab
                for _ in 0..<3 { if let up = top.element("AXParent"), up.role != "AXWindow", up.role != "AXSplitGroup" { top = up } }
                var count = 0
                func list(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 14, count < 60 else { return }
                    let role = element.role
                    let text = [element.string("AXDescription"), element.string("AXTitle"), (element.attribute("AXValue") as? String) ?? ""].filter { !$0.isEmpty }.joined(separator: " | ")
                    if !text.isEmpty { count += 1; lines.append("\(String(repeating: " ", count: depth))\(role) \(text.prefix(90))") }
                    for child in element.children { list(child, depth + 1) }
                }
                list(top, 0)
            case "deltitles":
                // Removes every caption title drawn in the named project's timeline. For clearing a scratch project.
                guard rest.count == 1, fcp.projectName == rest[0] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                let titles = fcp.captions()
                guard !titles.isEmpty, fcp.select(titles.map(\.element)) else { lines.append("no captions selected (\(titles.count) drawn)"); break }
                try await Task.sleep(nanoseconds: 300_000_000)
                let chosen = fcp.selected
                guard chosen.count == titles.count, chosen.allSatisfy({ TimelineItem($0).isCaption }) else { lines.append("selection is not the captions: \(chosen.count) of \(titles.count)"); break }
                try await fcp.choose(["Edit", "Delete"])
                try await Task.sleep(nanoseconds: 500_000_000)
                lines.append("deleted \(titles.count) captions, \(fcp.captions().count) left")
            case "guardmenu":
                // Chooses a menu command only while the named project is the open timeline.
                guard rest.count > 1, fcp.projectName == rest[0] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                try await fcp.choose(Array(rest.dropFirst()))
                lines.append("chose \(rest.dropFirst().joined(separator: " > ")) on \(fcp.projectName)")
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
                // Chooses the caption command in the Services menu, but only while nothing or one title is selected,
                // so the helper answers with a message and changes nothing. Add a project name to refuse on any other timeline.
                let chosen = fcp.selected.map(TimelineItem.init)
                guard chosen.isEmpty || (chosen.count == 1 && chosen[0].isTitle) else { lines.append("refused: a clip is selected") ; break }
                guard rest.isEmpty || fcp.projectName == rest[0] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                let item = fcp.menuItem(["Final Cut Pro", "Services", "Generate Quoted Captions"])
                lines.append("service item key: \(item?.string("AXMenuItemCmdChar") ?? "?") pressed: \(item?.press() == true)")
                for _ in 0..<6 {
                    try await Task.sleep(nanoseconds: 500_000_000)
                    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
                    let ours = windows.filter { ($0[kCGWindowOwnerName as String] as? String ?? "").contains("FCP Toolkit") }
                    if !ours.isEmpty { lines.append("notice window: \(ours.map { "\($0[kCGWindowBounds as String] ?? "") layer \($0[kCGWindowLayer as String] ?? "")" })"); break }
                }
            case "cut":
                // Cuts one clip a number of frames after its start, the way an editor would with the Blade command.
                // Final Cut only blades while it is the app in front, so it is brought forward for a moment and the
                // app that was in front is put back. Arguments: project, clip label, clip start timecode, frames.
                guard rest.count == 4, fcp.projectName == rest[0], let count = Int(rest[3]) else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                var target: AXUIElement?
                func find(_ parent: AXUIElement) {
                    for child in parent.children where target == nil {
                        if child.role == "AXLayoutItem" {
                            let item = TimelineItem(child)
                            if item.label == rest[1], item.start == rest[2] { target = child }
                        } else if child.role == "AXGroup" { find(child) }
                    }
                }
                find(fcp.area)
                guard let target else { lines.append("clip not found"); break }
                let previous = NSWorkspace.shared.frontmostApplication
                _ = fcp.process.activate(options: [])
                try await Task.sleep(nanoseconds: 900_000_000)
                let skimming = fcp.isChecked(["View", "Skimming"])
                if skimming { try await fcp.choose(["View", "Skimming"]) }
                lines.append("selected: \(fcp.select([target]))")
                try await Task.sleep(nanoseconds: 300_000_000)
                try await fcp.choose(["Mark", "Go to", "Range Start"])
                for _ in 0..<count { try await fcp.choose(["Mark", "Next", "Frame"]) }
                try await Task.sleep(nanoseconds: 300_000_000)
                lines.append("playhead: \(fcp.playhead ?? "?")")
                try await fcp.choose(["Trim", "Blade"])
                try await Task.sleep(nanoseconds: 500_000_000)
                if skimming { try await fcp.choose(["View", "Skimming"]) }
                _ = previous?.activate(options: [])
                lines.append("front again: \(previous?.bundleIdentifier ?? "?")")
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
            case "copyall":
                // Saves Final Cut's clipboard data for the whole timeline of one named project. Changes nothing but the selection.
                guard rest.count == 2, fcp.projectName == rest[1] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                let before = fcp.selected
                let pasteboard = NSPasteboard.general
                let saved = ClipboardSnapshot(pasteboard)
                _ = fcp.area.set("AXFocused", kCFBooleanTrue)
                try await fcp.choose(["Edit", "Select All"])
                try await Task.sleep(nanoseconds: 800_000_000)
                lines.append("selected \(fcp.selected.count) items")
                let change = pasteboard.changeCount
                try await fcp.choose(["Edit", "Copy"])
                for _ in 0..<100 where pasteboard.changeCount == change { try await Task.sleep(nanoseconds: 100_000_000) }
                if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(finalCutClipboardType)) {
                    try data.write(to: URL(fileURLWithPath: rest[0]))
                    lines.append("saved \(data.count) bytes")
                }
                saved.restore(to: pasteboard)
                _ = fcp.select(before)
            case "selectall":
                // What the helper's copy of the whole timeline holds when something was selected before, and what is selected afterwards.
                // Changes nothing but the selection: selectall <project> <text in a label, or "" for nothing> [how many] [where to scroll to then, 0 to 1]
                guard rest.count > 1, fcp.projectName == rest[0] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                var parent = fcp.area.element("AXParent")
                while let current = parent, current.role != "AXScrollArea" { parent = current.element("AXParent") }
                let bar = parent?.element("AXHorizontalScrollBar")
                let items = rest[1].isEmpty ? [] : Array(fcp.items { $0.contains(rest[1]) }.prefix(max(0, rest.count > 2 ? Int(rest[2]) ?? 1 : 1)))
                lines.append("selecting \(items.count): \(fcp.select(items))")
                try await Task.sleep(nanoseconds: 300_000_000)
                lines.append("selected \(fcp.selected.count): \(fcp.selected.prefix(3).map { $0.string("AXDescription") }.joined(separator: " | "))")
                if rest.count > 3, let place = Double(rest[3]), let bar {
                    _ = bar.set("AXValue", place as CFNumber)
                    try await Task.sleep(nanoseconds: 700_000_000)
                    lines.append("scrolled to \(bar.attribute("AXValue").map { "\($0)" } ?? "?"): selected \(fcp.selected.count)")
                }
                lines.append("Deselect All can be chosen: \(fcp.menuItem(["Edit", "Deselect All"])?.attribute("AXEnabled").map { "\($0)" } ?? "?")")
                let saved = ClipboardSnapshot(NSPasteboard.general)
                let began = Date()
                do {
                    let data = try await MixDriver.copyTimeline(fcp)
                    let timeline = try MixTimeline(clipboard: data)
                    lines.append(String(format: "copied %d bytes in %.1f s: %d clips, %d titles", data.count, Date().timeIntervalSince(began), timeline.clips.count, timeline.titles.count))
                } catch { lines.append("error: \(error.localizedDescription)") }
                saved.restore(to: NSPasteboard.general)
                lines.append("selected afterwards \(fcp.selected.count): \(fcp.selected.prefix(3).map { $0.string("AXDescription") }.joined(separator: " | "))")
            case "geometry":
                // Every clip with its on-screen frame, nesting depth and order, as tab-separated lines.
                var order = 0
                func frame(_ element: AXUIElement) -> String {
                    var point = CGPoint.zero, size = CGSize.zero
                    if let position = element.attribute("AXPosition"), let extent = element.attribute("AXSize") {
                        AXValueGetValue(position as! AXValue, .cgPoint, &point)
                        AXValueGetValue(extent as! AXValue, .cgSize, &size)
                    }
                    return "\(point.x)\t\(point.y)\t\(size.width)\t\(size.height)"
                }
                func collect(_ parent: AXUIElement, _ depth: Int) {
                    for child in parent.children {
                        let role = child.role
                        if role == "AXLayoutItem" {
                            let item = TimelineItem(child)
                            lines.append("\(order)\t\(depth)\t\(frame(child))\t\(item.start)\t\(item.end)\t\(item.label)")
                            order += 1
                            collect(child, depth + 1)
                        } else if role == "AXGroup" { collect(child, depth) }
                    }
                }
                lines.append("area\t\(frame(fcp.area))\t\(fcp.projectName)")
                collect(fcp.area, 0)
            case "nudge":
                // Raises or lowers clip volume in 1 dB steps. Input lines: delta \t order \t label, where order is the
                // clip's index in the same walk the geometry mode prints. Refuses any project but the one named.
                guard rest.count >= 2, fcp.projectName == rest[1] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                var elements = [AXUIElement]()
                func collect(_ parent: AXUIElement) {
                    for child in parent.children {
                        let role = child.role
                        if role == "AXLayoutItem" { elements.append(child); collect(child) } else if role == "AXGroup" { collect(child) }
                    }
                }
                collect(fcp.area)
                var groups = [Int: [AXUIElement]]()
                var wrong = 0
                for line in (try String(contentsOfFile: rest[0], encoding: .utf8)).split(separator: "\n") {
                    let parts = line.components(separatedBy: "\t")
                    guard parts.count >= 3, let delta = Int(parts[0]), let order = Int(parts[1]), order < elements.count else { wrong += 1; continue }
                    guard elements[order].string("AXDescription") == parts[2] else { wrong += 1; continue }
                    groups[delta, default: []].append(elements[order])
                }
                guard wrong == 0 else { lines.append("refused: \(wrong) clips no longer match the snapshot"); break }
                let before = fcp.selected
                for delta in groups.keys.sorted() where delta != 0 {
                    let all = groups[delta]!
                    for begin in stride(from: 0, to: all.count, by: 50) {
                        let chunk = Array(all[begin..<min(all.count, begin + 50)])
                        guard (try? FinalCut())?.projectName == rest[1] else { lines.append("stopped: project changed"); return }
                        guard fcp.select(chunk) else { lines.append("\(delta): could not select \(chunk.count)"); continue }
                        try await Task.sleep(nanoseconds: 350_000_000)
                        let chosen = fcp.selected
                        guard chosen.count == chunk.count else { lines.append("\(delta): selected \(chosen.count) of \(chunk.count), skipped"); continue }
                        let command = delta > 0 ? "Up (+1 dB)" : "Down (-1 dB)"
                        var pressed = 0
                        for _ in 0..<abs(delta) {
                            try await fcp.choose(["Modify", "Adjust Volume", command])
                            pressed += 1
                            try await Task.sleep(nanoseconds: 150_000_000)
                        }
                        lines.append("\(delta): \(chunk.count) clips, \(pressed) steps")
                    }
                }
                _ = fcp.select(before)
            case "scrollinfo":
                var parent = fcp.area.element("AXParent")
                while let current = parent, current.role != "AXScrollArea" { parent = current.element("AXParent") }
                guard let scroll = parent, let bar = scroll.element("AXHorizontalScrollBar") else { lines.append("no scroll area"); break }
                var view = CGSize.zero, whole = CGSize.zero
                if let extent = scroll.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &view) }
                if let extent = fcp.area.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &whole) }
                lines.append("view \(view.width) area \(whole.width) bar \(String(describing: bar.attribute("AXValue"))) items \(fcp.area.children.count)")
                if let target = rest.first.flatMap({ Double($0) }) {
                    lines.append("set \(bar.set("AXValue", target as CFNumber))")
                    try await Task.sleep(nanoseconds: 700_000_000)
                    lines.append("bar now \(String(describing: bar.attribute("AXValue")))")
                }
            case "survey", "sweep":
                // Final Cut can only select or time clips it is drawing, so both modes walk the timeline view along in sections.
                // survey: prints label \t start \t end \t row for every clip.
                // sweep: reads lines of delta \t start timecode \t label and changes those clips' volume in 1 dB steps,
                //        printing start \t label \t delta for each clip changed. Refuses any project but the one named.
                let applying = mode == "sweep"
                let name = applying ? (rest.count > 1 ? rest[1] : "") : (rest.first ?? "")
                guard fcp.projectName == name else { lines.append("# refused: timeline shows \(fcp.projectName)"); break }
                var parent = fcp.area.element("AXParent")
                while let current = parent, current.role != "AXScrollArea" { parent = current.element("AXParent") }
                guard let scroll = parent, let bar = scroll.element("AXHorizontalScrollBar") else { lines.append("# no scroll area"); break }
                var view = CGSize.zero, whole = CGSize.zero
                if let extent = scroll.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &view) }
                if let extent = fcp.area.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &whole) }
                var wanted = [String: Int]()
                if applying {
                    for line in (try String(contentsOfFile: rest[0], encoding: .utf8)).split(separator: "\n") {
                        let parts = line.components(separatedBy: "\t")
                        if parts.count >= 3, let delta = Int(parts[0]), delta != 0 { wanted[parts[2] + "|" + parts[1]] = delta }
                    }
                }
                func drawn() -> [(key: String, item: TimelineItem)] {
                    var found = [(String, TimelineItem)]()
                    func collect(_ parent: AXUIElement) {
                        for child in parent.children {
                            let role = child.role
                            if role == "AXLayoutItem" {
                                let item = TimelineItem(child)
                                if !item.start.isEmpty { found.append((item.label + "|" + item.start, item)) }
                                collect(child)
                            } else if role == "AXGroup" { collect(child) }
                        }
                    }
                    collect(fcp.area)
                    return found
                }
                let original = bar.attribute("AXValue")
                let step = max(0.02, min(1, Double(view.width) / max(Double(whole.width), 1)) * 0.6)
                var position = 0.0
                var done = Set<String>()
                var log = [String]()
                while true {
                    guard (try? FinalCut())?.projectName == name else { log.append("stopped: project changed"); break }
                    _ = bar.set("AXValue", min(position, 1) as CFNumber)
                    try await Task.sleep(nanoseconds: 800_000_000)
                    let visible = drawn()
                    if applying {
                        var groups = [Int: [(String, AXUIElement)]]()
                        var grouped = Set<String>()
                        for (key, item) in visible {
                            guard let delta = wanted[key], !done.contains(key), grouped.insert(key).inserted else { continue }
                            groups[delta, default: []].append((key, item.element))
                        }
                        for delta in groups.keys.sorted() {
                            let group = groups[delta]!
                            guard fcp.select(group.map(\.1)) else { continue }
                            try await Task.sleep(nanoseconds: 300_000_000)
                            guard fcp.selected.count == group.count else { log.append("at \(position): \(delta) selected \(fcp.selected.count) of \(group.count), retry later"); continue }
                            if rest.count > 2, rest[2] == "@select" {
                                // Leave these clips selected and the view where it is, for inspection.
                                lines.append("# left \(group.count) selected at \(position)")
                                return
                            }
                            if let effect = rest.count > 2 ? rest[2] : nil {
                                // Apply a named effect from the open Effects browser to the selected clips, once.
                                var image: AXUIElement?
                                func find(_ element: AXUIElement, _ depth: Int) {
                                    guard depth < 24, image == nil else { return }
                                    let role = element.role
                                    if role == "AXImage", element.string("AXTitle") == effect { image = element; return }
                                    if role == "AXLayoutArea" || role == "AXOutline" { return }
                                    for child in element.children { find(child, depth + 1) }
                                }
                                find(fcp.window, 0)
                                var names: CFArray?
                                if let image { AXUIElementCopyActionNames(image, &names) }
                                guard let image, let action = ((names as? [String]) ?? []).first(where: { $0.contains("Apply to Selected") }),
                                      AXUIElementPerformAction(image, action as CFString) == .success else {
                                    log.append("at \(position): effect \(effect) could not be applied"); continue
                                }
                                try await Task.sleep(nanoseconds: 600_000_000)
                                if effect == "Gain" {
                                    // The inspector shows the new effect for the whole selection. Set its amount: 0 dB sits at 0.8 of the slider's travel.
                                    func control(_ wanted: String) -> AXUIElement? {
                                        var target: AXUIElement?
                                        func search(_ element: AXUIElement, _ depth: Int) {
                                            guard depth < 24, target == nil else { return }
                                            if element.string("AXDescription") == wanted { target = element; return }
                                            let role = element.role
                                            if role == "AXLayoutArea" || role == "AXOutline" || role == "AXGrid" { return }
                                            for child in element.children { search(child, depth + 1) }
                                        }
                                        search(fcp.window, 0)
                                        return target
                                    }
                                    if control("gain [db] slider") == nil { _ = control("toggle parameters")?.press(); try await Task.sleep(nanoseconds: 500_000_000) }
                                    let set = control("gain [db] slider")?.set("AXValue", ((Double(delta) + 96) / 120) as CFNumber) == true
                                    try await Task.sleep(nanoseconds: 400_000_000)
                                    let shown = control("gain [db] scrubber").map { String(describing: $0.attribute("AXValue") ?? "" as CFString) } ?? "?"
                                    log.append("gain \(delta) on \(group.count) clips: set \(set), inspector shows \(shown)")
                                }
                            } else {
                            let command = delta > 0 ? "Up (+1 dB)" : "Down (-1 dB)"
                            for _ in 0..<abs(delta) {
                                try await fcp.choose(["Modify", "Adjust Volume", command])
                                try await Task.sleep(nanoseconds: 120_000_000)
                            }
                            }
                            for (key, _) in group { done.insert(key); lines.append("\(key)\t\(delta)") }
                        }
                        if done.count == wanted.count { break }
                    } else {
                        for (key, item) in visible where done.insert(key + "|" + item.end).inserted {
                            var point = CGPoint.zero
                            if let position = item.element.attribute("AXPosition") { AXValueGetValue(position as! AXValue, .cgPoint, &point) }
                            lines.append("\(item.label)\t\(item.start)\t\(item.end)\t\(point.y)")
                        }
                    }
                    if position >= 1 { break }
                    position += step
                }
                if applying { _ = fcp.select([]) }
                if let original { _ = bar.set("AXValue", original) }
                lines.append("# done \(done.count)\(applying ? " of \(wanted.count)" : ""); step \(step); view \(view.width) of \(whole.width)")
                lines += log.map { "# " + $0 }
            case "effect":
                // Lists (and with "apply", performs) the accessibility actions of an effect thumbnail in the Effects browser.
                var matches = [AXUIElement]()
                func find(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 24 else { return }
                    let role = element.role
                    if role == "AXImage", element.string("AXTitle") == rest[0] { matches.append(element) }
                    if role == "AXLayoutArea" || role == "AXOutline" { return }
                    for child in element.children { find(child, depth + 1) }
                }
                find(fcp.window, 0)
                lines.append("found \(matches.count)")
                for image in matches {
                    var names: CFArray?
                    AXUIElementCopyActionNames(image, &names)
                    let actions = (names as? [String]) ?? []
                    lines.append("actions: \(actions.map { $0.replacingOccurrences(of: "\n", with: " ") })")
                    lines.append("parent: \(image.element("AXParent")?.role ?? "") help: \(image.string("AXHelp")) desc: \(image.string("AXDescription")) selected: \(String(describing: image.attribute("AXSelected")))")
                }
                if rest.contains("apply"), let image = matches.first {
                    var names: CFArray?
                    AXUIElementCopyActionNames(image, &names)
                    if let action = ((names as? [String]) ?? []).first(where: { $0.contains("Name:") }) {
                        lines.append("performed: \(AXUIElementPerformAction(image, action as CFString).rawValue)")
                    }
                }
            case "press":
                // Presses the first control in the window whose description matches.
                var target: AXUIElement?
                func find(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 24, target == nil else { return }
                    if element.string("AXDescription") == rest[0] { target = element; return }
                    let role = element.role
                    if role == "AXLayoutArea" || role == "AXOutline" || role == "AXGrid" { return }
                    for child in element.children { find(child, depth + 1) }
                }
                find(fcp.window, 0)
                lines.append("pressed: \(target?.press() == true) value: \(String(describing: target?.attribute("AXValue")))")
            case "setvalue":
                // Sets the value of the first control whose description matches, then reads back named controls.
                func find(_ wanted: String) -> AXUIElement? {
                    var target: AXUIElement?
                    func search(_ element: AXUIElement, _ depth: Int) {
                        guard depth < 24, target == nil else { return }
                        if element.string("AXDescription") == wanted { target = element; return }
                        let role = element.role
                        if role == "AXLayoutArea" || role == "AXOutline" || role == "AXGrid" { return }
                        for child in element.children { search(child, depth + 1) }
                    }
                    search(fcp.window, 0)
                    return target
                }
                if let control = find(rest[0]), let number = Double(rest[1]) {
                    lines.append("set: \(control.set("AXValue", number as CFNumber))")
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                for name in rest.dropFirst(2) + [rest[0]] {
                    lines.append("\(name) = \(String(describing: find(name)?.attribute("AXValue")))")
                }
            case "dial":
                // Sets Loudness (Amount and Uniformity), the clip's volume and an existing Gain effect on listed clips, one at a
                // time, through the Audio inspector, which must be showing. For balancing a project by hand.
                // Arguments: file, project, total frames, frames a second.
                // Input lines: start timecode \t label \t amount \t uniformity \t volume \t gain. An empty field is left as it
                // is, "off" as the amount unticks Loudness. It stops when the project changes or Final Cut comes to the front.
                guard rest.count >= 4, fcp.projectName == rest[1], let total = Double(rest[2]), let rate = Double(rest[3]) else { lines.append("# refused: timeline shows \(fcp.projectName)"); break }
                var parent = fcp.area.element("AXParent")
                while let current = parent, current.role != "AXScrollArea" { parent = current.element("AXParent") }
                guard let scroll = parent else { lines.append("# no scroll area"); break }
                let bar = scroll.element("AXHorizontalScrollBar")
                var view = CGSize.zero, whole = CGSize.zero
                if let extent = scroll.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &view) }
                if let extent = fcp.area.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &whole) }
                func frames(_ timecode: String) -> Double {
                    let t = TimelineItem.fields(timecode)
                    return t.count == 4 ? Double((t[0] * 60 + t[1]) * 60 + t[2]) * rate + Double(t[3]) : 0
                }
                guard let inspector = fcp.window.firstDescendant(depth: 20, skipping: FinalCut.panelsToSkip, matching: {
                    $0.role == "AXScrollArea" && $0.string("AXDescription") == "inspector"
                }) else { lines.append("# inspector not showing"); break }
                var containers = [inspector]
                while containers.count < 5, let up = containers.last?.element("AXParent"), up.role != "AXWindow" { containers.append(up) }
                func control(_ wanted: String) -> AXUIElement? {
                    for container in containers where !container.role.isEmpty {
                        if let found = container.firstDescendant(depth: 12, skipping: FinalCut.panelsToSkip, matching: { $0.string("AXDescription") == wanted }) { return found }
                    }
                    return nil
                }
                // Several sections have an "amount slider". The one for Loudness is the first after the Loudness check box.
                func after(_ anchor: String, _ wanted: String) -> AXUIElement? {
                    var seen = false, found: AXUIElement?
                    func walk(_ element: AXUIElement, _ depth: Int) {
                        guard depth < 14, found == nil else { return }
                        let description = element.string("AXDescription")
                        if description == anchor { seen = true } else if seen, description == wanted { found = element; return }
                        else if seen, description.hasSuffix("check box"), description != anchor { seen = false }
                        for child in element.children { walk(child, depth + 1) }
                    }
                    for container in containers where !container.role.isEmpty && found == nil { seen = false; walk(container, 0) }
                    return found
                }
                func number(_ element: AXUIElement?) -> Double? {
                    guard let value = element?.attribute("AXValue") else { return nil }
                    if let number = value as? NSNumber { return number.doubleValue }
                    let text = (value as? String ?? "").replacingOccurrences(of: "−", with: "-").filter { "0123456789.-".contains($0) }
                    return Double(text)
                }
                // Homes a slider in on the value its text field shows.
                func turn(_ slider: () -> AXUIElement?, shown: () -> Double?, to wanted: Double, tolerance: Double) async throws -> Double? {
                    guard let first = slider() else { return nil }
                    if let now = shown(), abs(now - wanted) <= tolerance { return now }
                    var low = number(first.element("AXMinValue").map { $0 }) ?? ((first.attribute("AXMinValue") as? NSNumber)?.doubleValue ?? 0)
                    var high = (first.attribute("AXMaxValue") as? NSNumber)?.doubleValue ?? 1
                    low = (first.attribute("AXMinValue") as? NSNumber)?.doubleValue ?? low
                    // The ends first: a percentage slider at its top is exactly 100, which halving never reaches.
                    for (edge, value) in [(high, 100.0), (low, 0.0)] where abs(wanted - value) < 0.01 {
                        if slider()?.set("AXValue", edge as CFNumber) == true {
                            try await Task.sleep(nanoseconds: 250_000_000)
                            if let now = shown(), abs(now - wanted) <= 0.01 { return now }
                        }
                    }
                    for _ in 0..<18 {
                        let middle = (low + high) / 2
                        guard slider()?.set("AXValue", middle as CFNumber) == true else { break }
                        try await Task.sleep(nanoseconds: 220_000_000)
                        guard let now = shown() else { break }
                        if abs(now - wanted) <= tolerance { return now }
                        if now < wanted { low = middle } else { high = middle }
                    }
                    return shown()
                }
                func locate(_ label: String, _ start: String) -> AXUIElement? {
                    var found: AXUIElement?
                    func collect(_ parent: AXUIElement) {
                        for child in parent.children where found == nil {
                            let role = child.role
                            if role == "AXLayoutItem" {
                                if child.string("AXDescription") == label, TimelineItem(child).start == start { found = child; return }
                                collect(child)
                            } else if role == "AXGroup" { collect(child) }
                        }
                    }
                    collect(fcp.area)
                    if found != nil { return found }
                    // A clip that follows a transition is drawn starting up to half the transition earlier. Take the clip
                    // of that name that starts nearest, within two thirds of a second, when there is only one such.
                    var near = [(Double, AXUIElement)]()
                    func gather(_ parent: AXUIElement) {
                        for child in parent.children {
                            let role = child.role
                            if role == "AXLayoutItem" {
                                if child.string("AXDescription") == label {
                                    let distance = abs(frames(TimelineItem(child).start) - frames(start))
                                    if distance <= rate * 0.67, !TimelineItem(child).start.isEmpty { near.append((distance, child)) }
                                }
                                gather(child)
                            } else if role == "AXGroup" { gather(child) }
                        }
                    }
                    gather(fcp.area)
                    near.sort { $0.0 < $1.0 }
                    if let first = near.first, near.count == 1 || near[1].0 > first.0 + 1 { return first.1 }
                    return nil
                }
                let original = bar?.attribute("AXValue")
                let before = fcp.selected
                for line in (try String(contentsOfFile: rest[0], encoding: .utf8)).split(separator: "\n") {
                    let parts = line.components(separatedBy: "\t") + ["", "", "", "", ""]
                    guard parts[0].contains(":") else { continue }
                    guard (try? FinalCut())?.projectName == rest[1] else { lines.append("# stopped: project changed"); break }
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier != fcp.process.processIdentifier else { lines.append("# stopped: Final Cut came to the front"); break }
                    let centre = frames(parts[0]) / total * Double(whole.width)
                    var element = locate(parts[1], parts[0])
                    for offset in [0.5, 0.2, 0.8] where element == nil {
                        guard let bar else { break }
                        let value = max(0, min(1, (centre - Double(view.width) * offset) / max(Double(whole.width - view.width), 1)))
                        _ = bar.set("AXValue", value as CFNumber)
                        try await Task.sleep(nanoseconds: 700_000_000)
                        element = locate(parts[1], parts[0])
                    }
                    guard let element, fcp.select([element]) else { lines.append("\(parts[0])\t\(parts[1])\tnot found"); continue }
                    try await Task.sleep(nanoseconds: 450_000_000)
                    guard fcp.selected.count == 1 else { lines.append("\(parts[0])\t\(parts[1])\tnot selected"); continue }
                    var notes = [String]()
                    if !parts[2].isEmpty || !parts[3].isEmpty {
                        guard let box = control("loudness check box") else { lines.append("\(parts[0])\t\(parts[1])\tno loudness control"); continue }
                        let was = (box.attribute("AXValue") as? NSNumber)?.intValue ?? -1
                        let wantOn = parts[2] != "off"
                        if (was == 1) != wantOn { _ = box.press(); try await Task.sleep(nanoseconds: 700_000_000) }
                        notes.append("loudness \(was)→\((control("loudness check box")?.attribute("AXValue") as? NSNumber)?.intValue ?? -1)")
                        if wantOn {
                            if let wanted = Double(parts[3]) {
                                let had = number(after("loudness check box", "uniformity scrubber"))
                                let now = try await turn({ after("loudness check box", "uniformity slider") }, shown: { number(after("loudness check box", "uniformity scrubber")) }, to: wanted, tolerance: 0.6)
                                notes.append("uniformity \(had.map { String(format: "%.0f", $0) } ?? "?")→\(now.map { String(format: "%.1f", $0) } ?? "?")")
                            }
                            if let wanted = Double(parts[2]) {
                                let had = number(after("loudness check box", "amount scrubber"))
                                let now = try await turn({ after("loudness check box", "amount slider") }, shown: { number(after("loudness check box", "amount scrubber")) }, to: wanted, tolerance: 0.6)
                                notes.append("amount \(had.map { String(format: "%.0f", $0) } ?? "?")→\(now.map { String(format: "%.1f", $0) } ?? "?")")
                            }
                        }
                    }
                    if let wanted = Double(parts[4]) {
                        let had = number(control("volume scrubber"))
                        if let had, abs((wanted - had).rounded() - (wanted - had)) < 0.05, abs(wanted - had) <= 24 {
                            let steps = Int((wanted - had).rounded())
                            for _ in 0..<abs(steps) {
                                try await fcp.choose(["Modify", "Adjust Volume", steps > 0 ? "Up (+1 dB)" : "Down (-1 dB)"])
                                try await Task.sleep(nanoseconds: 130_000_000)
                            }
                            try await Task.sleep(nanoseconds: 200_000_000)
                        } else {
                            _ = try await turn({ control("volume slider") }, shown: { number(control("volume scrubber")) }, to: wanted, tolerance: 0.06)
                        }
                        notes.append("volume \(had.map { String(format: "%.1f", $0) } ?? "?")→\(number(control("volume scrubber")).map { String(format: "%.1f", $0) } ?? "?")")
                    }
                    if let wanted = Double(parts[5]), control("gain check box") != nil {
                        if control("gain [db] slider") == nil { _ = control("toggle parameters")?.press(); try await Task.sleep(nanoseconds: 500_000_000) }
                        let had = number(control("gain [db] scrubber"))
                        _ = control("gain [db] slider")?.set("AXValue", ((wanted + 96) / 120) as CFNumber)
                        try await Task.sleep(nanoseconds: 350_000_000)
                        notes.append("gain \(had.map { String(format: "%.1f", $0) } ?? "?")→\(number(control("gain [db] scrubber")).map { String(format: "%.1f", $0) } ?? "?")")
                    }
                    lines.append("\(parts[0])\t\(parts[1])\t" + notes.joined(separator: ", "))
                }
                _ = fcp.select(before)
                if let original, let bar { _ = bar.set("AXValue", original) }
            case "visit":
                // Jumps the timeline view straight to each listed clip and sets its Gain effect amount.
                // Arguments: file, project, total frames. Input lines: gain dB \t start timecode \t label \t apply|set
                guard rest.count >= 3, fcp.projectName == rest[1], let total = Double(rest[2]) else { lines.append("# refused: timeline shows \(fcp.projectName)"); break }
                var parent = fcp.area.element("AXParent")
                while let current = parent, current.role != "AXScrollArea" { parent = current.element("AXParent") }
                guard let scroll = parent, let bar = scroll.element("AXHorizontalScrollBar") else { lines.append("# no scroll area"); break }
                var view = CGSize.zero, whole = CGSize.zero
                if let extent = scroll.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &view) }
                if let extent = fcp.area.attribute("AXSize") { AXValueGetValue(extent as! AXValue, .cgSize, &whole) }
                func frames(_ timecode: String) -> Double {
                    let t = TimelineItem.fields(timecode)
                    return t.count == 4 ? Double(((t[0] * 60 + t[1]) * 60 + t[2]) * 60 + t[3]) : 0
                }
                // Searching the whole window is slow, so find the inspector once and look only inside it.
                guard let inspector = fcp.window.firstDescendant(depth: 20, skipping: FinalCut.panelsToSkip, matching: {
                    $0.role == "AXScrollArea" && $0.string("AXDescription") == "inspector"
                }) else { lines.append("# inspector not showing"); break }
                // Final Cut rebuilds parts of the inspector for each selection. Search outward from where it was,
                // starting with the nearest container that still exists, and stop before the slow parts of the window.
                var containers = [inspector]
                while containers.count < 5, let up = containers.last?.element("AXParent"), up.role != "AXWindow" { containers.append(up) }
                lines.append("# inspector containers: \(containers.map { $0.role + "/" + $0.string("AXIdentifier") })")
                func control(_ wanted: String) -> AXUIElement? {
                    for container in containers where !container.role.isEmpty {
                        if let found = container.firstDescendant(depth: 12, skipping: FinalCut.panelsToSkip, matching: { $0.string("AXDescription") == wanted }) { return found }
                    }
                    return nil
                }
                func locate(_ label: String, _ start: String) -> AXUIElement? {
                    var found: AXUIElement?
                    func collect(_ parent: AXUIElement) {
                        for child in parent.children where found == nil {
                            let role = child.role
                            if role == "AXLayoutItem" {
                                if child.string("AXDescription") == label, TimelineItem(child).start == start { found = child; return }
                                collect(child)
                            } else if role == "AXGroup" { collect(child) }
                        }
                    }
                    collect(fcp.area)
                    return found
                }
                var effectImage: AXUIElement?
                func find(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 24, effectImage == nil else { return }
                    let role = element.role
                    if role == "AXImage", element.string("AXTitle") == "Gain" { effectImage = element; return }
                    if role == "AXLayoutArea" || role == "AXOutline" { return }
                    for child in element.children { find(child, depth + 1) }
                }
                find(fcp.window, 0)
                var names: CFArray?
                if let effectImage { AXUIElementCopyActionNames(effectImage, &names) }
                let applyAction = ((names as? [String]) ?? []).first { $0.contains("Apply to Selected") }
                for line in (try String(contentsOfFile: rest[0], encoding: .utf8)).split(separator: "\n") {
                    let parts = line.components(separatedBy: "\t")
                    guard parts.count >= 4, let gain = Double(parts[0]) else { continue }
                    guard (try? FinalCut())?.projectName == rest[1] else { lines.append("# stopped: project changed"); break }
                    let began = Date()
                    let centre = frames(parts[1]) / total * Double(whole.width)
                    var element: AXUIElement?
                    for offset in [0.5, 0.2, 0.8] where element == nil {
                        let value = max(0, min(1, (centre - Double(view.width) * offset) / max(Double(whole.width - view.width), 1)))
                        _ = bar.set("AXValue", value as CFNumber)
                        try await Task.sleep(nanoseconds: 700_000_000)
                        element = locate(parts[2], parts[1])
                    }
                    guard let element, fcp.select([element]) else { lines.append("\(parts[1])\t\(parts[2])\tnot found"); continue }
                    try await Task.sleep(nanoseconds: 400_000_000)
                    guard fcp.selected.count == 1 else { lines.append("\(parts[1])\t\(parts[2])\tnot selected"); continue }
                    if parts[3] == "loudnessoff" {
                        // Switch off the Loudness enhancement in the Audio inspector for this one clip.
                        try await Task.sleep(nanoseconds: 300_000_000)
                        guard let box = control("loudness check box") else { lines.append("\(parts[1])\t\(parts[2])\tno loudness control"); continue }
                        let was = (box.attribute("AXValue") as? NSNumber)?.intValue ?? -1
                        if was != 0 { _ = box.press(); try await Task.sleep(nanoseconds: 400_000_000) }
                        let now = (control("loudness check box")?.attribute("AXValue") as? NSNumber)?.intValue ?? -1
                        lines.append("\(parts[1])\t\(parts[2])\tloudness \(was) -> \(now)")
                        continue
                    }
                    if parts[3] == "nudge" {
                        // Step this one clip's volume up or down by whole decibels.
                        let command = gain > 0 ? "Up (+1 dB)" : "Down (-1 dB)"
                        for _ in 0..<Int(abs(gain)) {
                            try await fcp.choose(["Modify", "Adjust Volume", command])
                            try await Task.sleep(nanoseconds: 150_000_000)
                        }
                        lines.append("\(parts[1])\t\(parts[2])\tnudged \(Int(gain))")
                        continue
                    }
                    if parts[3] == "apply" {
                        guard control("gain check box") == nil else { lines.append("\(parts[1])\t\(parts[2])\talready has gain, skipped"); continue }
                        guard let effectImage, let applyAction, AXUIElementPerformAction(effectImage, applyAction as CFString) == .success else { lines.append("\(parts[1])\t\(parts[2])\teffect failed"); continue }
                        try await Task.sleep(nanoseconds: 700_000_000)
                    }
                    if control("gain [db] slider") == nil { _ = control("toggle parameters")?.press(); try await Task.sleep(nanoseconds: 500_000_000) }
                    let set = control("gain [db] slider")?.set("AXValue", ((gain + 96) / 120) as CFNumber) == true
                    try await Task.sleep(nanoseconds: 400_000_000)
                    let shown = control("gain [db] scrubber").map { String(describing: $0.attribute("AXValue") ?? "" as CFString) } ?? "?"
                    lines.append("\(parts[1])\t\(parts[2])\tset \(set) shows \(shown) wanted \(gain) in \(Int(Date().timeIntervalSince(began)))s")
                }
                _ = fcp.select([])
            case "curve":
                // Gives one clip a volume line through Paste Attributes. Arguments: project, clip label, clip start timecode,
                // points as "seconds:dB,seconds:dB,…" (or "flat:dB"), then "look" to stop at the dialog or "go" to confirm it.
                guard rest.count >= 5, fcp.projectName == rest[0] else { lines.append("refused: timeline shows \(fcp.projectName)"); break }
                var target: AXUIElement?
                func find(_ parent: AXUIElement) {
                    for child in parent.children where target == nil {
                        if child.role == "AXLayoutItem" {
                            let item = TimelineItem(child)
                            if item.label == rest[1], item.start == rest[2] { target = child }
                        } else if child.role == "AXGroup" { find(child) }
                    }
                }
                find(fcp.area)
                guard let target, fcp.select([target]) else { lines.append("clip not found"); break }
                try await Task.sleep(nanoseconds: 300_000_000)
                let pasteboard = NSPasteboard.general
                let type = NSPasteboard.PasteboardType(finalCutClipboardType)
                let saved = ClipboardSnapshot(pasteboard)
                // A sixth argument names a saved clipboard file to paste from, in place of a copy of the clip itself.
                var source: Data?
                if rest.count > 5 { source = try Data(contentsOf: URL(fileURLWithPath: rest[5])) } else {
                    let change = pasteboard.changeCount
                    try await fcp.choose(["Edit", "Copy"])
                    for _ in 0..<30 where pasteboard.changeCount == change { try await Task.sleep(nanoseconds: 100_000_000) }
                    source = pasteboard.data(forType: type)
                }
                guard let copied = source, var outer = try BinaryPlist.read(copied).dict, let inner = outer["ffpasteboardobject"]?.data else { lines.append("nothing copied"); break }
                var archive = try KeyedArchive(data: inner)
                var written = 0
                for index in 1..<archive.objects.count {
                    guard let stack = archive.reference(index, "audioEffects"), let channels = archive.reference(stack, "audioChannelsData"),
                          let slot = archive.entries(channels)["audioLevelChannelData"], let blob = archive.objects[slot].data,
                          let document = String(data: blob, encoding: .utf8), let old = VolumeCurve(document: document) else { continue }
                    var curve = VolumeCurve(level: old.level)
                    if rest[3].hasPrefix("flat:") { curve.level = Double(rest[3].dropFirst(5)) ?? 0 } else {
                        curve.points = rest[3].split(separator: ",").compactMap { pair in
                            let parts = pair.split(separator: ":").compactMap { Double($0) }
                            return parts.count == 2 ? VolumeCurve.Point(time: parts[0], level: parts[1]) : nil
                        }
                    }
                    guard let changed = curve.written(into: document) else { continue }
                    archive.objects[slot] = .data(Data(changed.utf8))
                    written += 1
                    lines.append("clip \(archive.string(index, "displayName") ?? "?"): was \(old.isFlat ? "flat \(old.level)" : "\(old.points.count) points"), now \(curve.isFlat ? "flat \(curve.level)" : "\(curve.points.count) points")")
                }
                guard written > 0 else { lines.append("the copied clip has no volume data: change its volume once first"); saved.restore(to: pasteboard); break }
                outer["ffpasteboardobject"] = .data(archive.data())
                pasteboard.clearContents()
                pasteboard.setData(BinaryPlist.write(.dict(outer)), forType: type)
                try await fcp.choose(["Edit", "Paste Attributes"])
                try await Task.sleep(nanoseconds: 1_200_000_000)
                // Describe whatever came up.
                var sheets = [AXUIElement]()
                for window in fcp.application.attribute("AXWindows") as? [AXUIElement] ?? [] {
                    if window.string("AXSubrole") == "AXDialog" || window.string("AXSubrole") == "AXSystemDialog" { sheets.append(window) }
                    sheets += window.children.filter { $0.role == "AXSheet" }
                }
                func walk(_ element: AXUIElement, _ depth: Int) {
                    guard depth < 12 else { return }
                    let role = element.role
                    if ["AXStaticText", "AXCheckBox", "AXButton", "AXPopUpButton", "AXRadioButton"].contains(role) {
                        lines.append(String(repeating: " ", count: depth) + "\(role) t='\(element.string("AXTitle"))' d='\(element.string("AXDescription"))' v=\(String(describing: element.attribute("AXValue") ?? "" as CFString)) enabled=\((element.attribute("AXEnabled") as? NSNumber)?.boolValue ?? false)")
                    }
                    for child in element.children { walk(child, depth + 1) }
                }
                lines.append("dialogs: \(sheets.count)")
                for sheet in sheets { lines.append("\(sheet.role) '\(sheet.string("AXTitle"))'"); walk(sheet, 1) }
                if rest[4] != "go" { lines.append("left open: look only") }
            case "rangevol":
                // Raises or lowers the volume of the first N frames of the selected clip, by marking a range and stepping volume.
                // Arguments: project, clip start timecode, frames, delta dB. The clip must already be the only selection.
                // A fifth argument gives the timeline's frame rate, 60 unless given. Drop-frame timecode is understood.
                guard rest.count >= 4, fcp.projectName == rest[0], let count = Int(rest[2]), let delta = Int(rest[3]) else { lines.append("refused"); break }
                let rate = rest.count > 4 ? Int(rest[4]) ?? 60 : 60
                let chosen = fcp.selected.map(TimelineItem.init)
                guard chosen.count == 1, chosen[0].start == rest[1], !chosen[0].isTitle else { lines.append("refused: selection is \(chosen.map(\.label)) \(chosen.first?.start ?? "")"); break }
                try await fcp.choose(["Mark", "Go to", "Range Start"])
                try await Task.sleep(nanoseconds: 500_000_000)
                guard fcp.playhead == rest[1] else { lines.append("playhead at \(fcp.playhead ?? "?"), expected \(rest[1])"); break }
                try await fcp.choose(["Mark", "Set Range Start"])
                try await Task.sleep(nanoseconds: 300_000_000)
                for _ in 0..<count { try await fcp.choose(["Mark", "Next", "Frame"]) }
                try await Task.sleep(nanoseconds: 500_000_000)
                let landed = fcp.playhead ?? "?"
                let moved = (MixDriver.frame(of: landed, rate: rate) ?? -1) - (MixDriver.frame(of: rest[1], rate: rate) ?? 0)
                lines.append("playhead now \(landed), moved \(moved) frames")
                guard moved == count else { lines.append("stopped: playhead did not land where expected"); break }
                try await fcp.choose(["Mark", "Set Range End"])
                try await Task.sleep(nanoseconds: 400_000_000)
                let command = delta > 0 ? "Up (+1 dB)" : "Down (-1 dB)"
                for _ in 0..<abs(delta) {
                    try await fcp.choose(["Modify", "Adjust Volume", command])
                    try await Task.sleep(nanoseconds: 150_000_000)
                }
                lines.append("adjusted range by \(delta) dB; undo title: \(fcp.undoTitle)")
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
