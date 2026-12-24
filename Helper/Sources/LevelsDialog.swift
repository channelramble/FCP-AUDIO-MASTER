import AppKit

/// The two levels a voices balance works to, as Final Cut's meters show them.
struct BalanceLevels: Equatable, Codable {
    /// Where the main speech of every clip should sit, in dB.
    var speech = -5.5
    /// The limiter: nothing may go above this, in dB.
    var limit = -4.0

    /// A level as typed: "-5.5", "−5,5" or "5.5" all mean -5.5. Levels are never above zero.
    static func parse(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "dB", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned), value.isFinite else { return nil }
        return -abs(value)
    }

    /// What is wrong with a pair of levels, in words. Nil when they can be used.
    var problem: String? {
        if limit < -24 { return "The limiter cannot be lower than -24 dB." }
        if speech < -40 { return "The speech level cannot be lower than -40 dB." }
        if speech > limit { return "The speech level cannot be above the limiter." }
        // Further under it a voice cannot be brought (`LoudnessPlanner.target` stops there). Until 3.4.2 such a pair was
        // taken, and speech asked for at -12 under a limiter of -1 ended at -9 or higher. The hundredth is for rounding.
        if limit - speech > 8.01 { return "The speech level cannot be more than 8 dB under the limiter." }
        return nil
    }
}

extension NSAlert {
    /// Shows the window and waits for its answer. The helper stays within Final Cut's reach meanwhile.
    ///
    /// macOS hands a Services command over only while the run loop is in its default mode, and a window that waits for
    /// an answer keeps it in another. Until 3.4.2 a command chosen while a window was up hung, Final Cut with it, and was
    /// carried out the moment the window closed: it stopped the balance that had just been started, or opened the
    /// window a second time. So the default mode gets its turn a few times a second.
    @MainActor func answer() -> NSApplication.ModalResponse {
        func letCommandsIn() {
            for _ in 0..<50 { guard CFRunLoopRunInMode(.defaultMode, 0, true) == .handledSource else { return } }
        }
        let turn = Timer(timeInterval: 0.2, repeats: true) { _ in MainActor.assumeIsolated { letCommandsIn() } }
        RunLoop.main.add(turn, forMode: .modalPanel)
        // Once more at the end, while the helper still counts as asking (`CaptionService.asking`).
        defer { turn.invalidate(); letCommandsIn() }
        if NSApp.mainMenu == nil { NSApp.mainMenu = Self.keys() }
        return runModal()
    }

    /// The keys for texts. ⌘V is the key of a menu item, also in a program whose menu bar is never seen: without the item it did
    /// nothing in the fields of these windows.
    @MainActor static func keys() -> NSMenu {
        let bar = NSMenu(), edit = NSMenu(title: "Edit"), holder = NSMenuItem()
        for (title, action, key) in [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] { edit.addItem(withTitle: title, action: action, keyEquivalent: key) }
        holder.submenu = edit
        bar.addItem(holder)
        return bar
    }
}

/// The screen at the start of a voices balance. The user asked for it on 2026-12-04, to set the two levels per job.
@MainActor
enum LevelsDialog {
    /// Asks for the levels. Nil when the user cancels. The fields start at the defaults every time.
    static func ask(_ start: BalanceLevels = BalanceLevels()) -> BalanceLevels? {
        // The helper never takes the keyboard otherwise. For this one screen it has to, and gives it back after.
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.setActivationPolicy(.accessory)
        defer {
            NSApp.setActivationPolicy(.prohibited)
            _ = previous?.activate(options: [])
        }
        var levels = start
        var message: String?
        while true {
            let (alert, speech, limit) = screen(levels, message: message)
            NSApp.activate(ignoringOtherApps: true)
            guard alert.answer() == .alertFirstButtonReturn else { return nil }
            (levels, message) = read(speech: speech.stringValue, limit: limit.stringValue, before: levels)
            if message == nil { return levels }
        }
    }

    /// The levels two typed fields come to, and what is wrong with them in words, if anything is. A field that cannot be
    /// read leaves its level as it was, and only its own: until 3.4.2 a slip in one field put the other back too.
    nonisolated static func read(speech: String, limit: String, before: BalanceLevels) -> (BalanceLevels, String?) {
        let typedSpeech = BalanceLevels.parse(speech), typedLimit = BalanceLevels.parse(limit)
        let levels = BalanceLevels(speech: typedSpeech ?? before.speech, limit: typedLimit ?? before.limit)
        guard typedSpeech != nil, typedLimit != nil else { return (levels, "Type each level as a number, such as -5.5.") }
        return (levels, levels.problem)
    }

    /// The screen itself: an alert with a field for each level.
    private static func screen(_ levels: BalanceLevels, message: String?) -> (NSAlert, NSTextField, NSTextField) {
        let alert = NSAlert()
        alert.messageText = "Balance Project Audio"
        alert.informativeText = message ?? "Levels for this run, as Final Cut's meters show them."
        alert.addButton(withTitle: "Balance")
        alert.addButton(withTitle: "Cancel")

        func field(_ value: Double) -> NSTextField {
            let field = NSTextField(string: String(format: "%g", value))
            field.alignment = .right
            field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            field.widthAnchor.constraint(equalToConstant: 64).isActive = true
            return field
        }
        func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.alignment = .right
            return label
        }
        let speech = field(levels.speech), limit = field(levels.limit)
        let grid = NSGridView(views: [
            [label("Main speech:"), speech, NSTextField(labelWithString: "dB")],
            [label("Limiter, nothing over:"), limit, NSTextField(labelWithString: "dB")],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        grid.setFrameSize(grid.fittingSize)
        alert.accessoryView = grid
        alert.window.initialFirstResponder = speech
        speech.nextKeyView = limit
        limit.nextKeyView = speech
        return (alert, speech, limit)
    }

    /// Saves a picture of the screen without showing it. For checking how it looks on a Mac with no display to look at.
    static func picture(to url: URL) -> Bool {
        let (alert, _, _) = screen(BalanceLevels(), message: nil)
        // Light, so that the text shows on the picture's white ground.
        alert.window.appearance = NSAppearance(named: .aqua)
        alert.layout()
        guard let view = alert.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
