import AppKit

/// The question every edit begins with: what kind of video it is. Both kinds had an entry of their own in the Services menu until the
/// user asked for a single one that asks (2026-12-25).
@MainActor
enum EditStyleDialog {
    /// Asks. Nil when the editor cancels. Return is for the kind that was chosen here last.
    static func ask(in defaults: UserDefaults = .standard) -> EditStyle? {
        // The helper never takes the keyboard otherwise. For this window it has to, and gives it back after.
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.setActivationPolicy(.accessory)
        defer {
            NSApp.setActivationPolicy(.prohibited)
            _ = previous?.activate(options: [])
        }
        let alert = window(last(in: defaults))
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.answer().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard EditStyle.allCases.indices.contains(answer) else { return nil }
        let chosen = EditStyle.allCases[answer]
        defaults.set(chosen.rawValue, forKey: "edit.style")
        return chosen
    }

    /// The kind that was chosen last, and Tech the first time.
    static func last(in defaults: UserDefaults = .standard) -> EditStyle { defaults.string(forKey: "edit.style").flatMap(EditStyle.init) ?? .tech }

    /// What a kind is for.
    static func explain(_ style: EditStyle) -> String {
        switch style {
        case .tech: return "One person and a device at the desk. Keeps the last good take of every line."
        case .vlog: return "A day out with friends. Keeps whole moments. Needs Claude or ChatGPT."
        }
    }

    /// The lines under the question. The arrows move Return from one kind to the other.
    ///
    /// No letters: the helper has to start first, and until its window is there Final Cut gets what is typed. T and V would have been the
    /// letters, and V switches the selected clips off there, which is the footage the edit is for. The arrows only move the playhead.
    private final class Kinds: NSGridView {
        /// The buttons of the kinds, from the top down.
        var buttons = [NSButton]()

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let steps: [NSEvent.SpecialKey: Int] = [.upArrow: -1, .leftArrow: -1, .downArrow: 1, .rightArrow: 1]
            guard event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]), let step = event.specialKey.flatMap({ steps[$0] }),
                  let now = buttons.firstIndex(where: { $0.keyEquivalent == "\r" }) else { return super.performKeyEquivalent(with: event) }
            let next = min(max(now + step, 0), buttons.count - 1)
            for (number, button) in buttons.enumerated() { button.keyEquivalent = number == next ? "\r" : "" }
            return true
        }
    }

    /// The window itself: an alert with a line about each kind, and a button for each.
    static func window(_ last: EditStyle) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "What type of video are you editing?"
        // As wide as the buttons are.
        let width: CGFloat = 228, picture: CGFloat = 30, gap: CGFloat = 8
        var rows = [[NSView]]()
        for style in EditStyle.allCases {
            let button = alert.addButton(withTitle: style.name)
            // What stands above the buttons is not said when VoiceOver comes to one of them.
            button.setAccessibilityHelp(explain(style))

            let symbol = NSImageView(image: NSImage(systemSymbolName: style == .tech ? "desktopcomputer" : "person.2.fill", accessibilityDescription: nil) ?? NSImage())
            symbol.symbolConfiguration = .init(pointSize: 18, weight: .regular)
            symbol.contentTintColor = .controlAccentColor
            // It is the picture's cell that VoiceOver would come to.
            symbol.cell?.setAccessibilityElement(false)
            let name = NSTextField(labelWithString: style.name)
            name.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            let line = NSTextField(wrappingLabelWithString: explain(style))
            line.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            line.textColor = .secondaryLabelColor
            line.isSelectable = false
            line.preferredMaxLayoutWidth = width - picture - gap
            let words = NSStackView(views: [name, line])
            (words.orientation, words.alignment, words.spacing) = (.vertical, .leading, 1)
            rows.append([symbol, words])
        }
        alert.addButton(withTitle: "Cancel")

        let kinds = Kinds(views: rows)
        kinds.buttons = Array(alert.buttons.prefix(EditStyle.allCases.count))
        (kinds.rowSpacing, kinds.columnSpacing) = (12, gap)
        kinds.column(at: 0).width = picture
        kinds.column(at: 0).xPlacement = .center
        kinds.setFrameSize(kinds.fittingSize)
        alert.accessoryView = kinds
        // An alert puts the button that has Return at the top when it is laid out. After that the buttons stay where they are, and here they
        // are in the same place every time.
        alert.layout()
        for (style, button) in zip(EditStyle.allCases, alert.buttons) { button.keyEquivalent = style == last ? "\r" : "" }
        return alert
    }

    /// Saves a picture of the window without showing it. For checking how it looks on a Mac with no display to look at.
    static func picture(to url: URL) -> Bool {
        let alert = window(last())
        // Light, so that the text shows on the picture's white ground.
        alert.window.appearance = NSAppearance(named: .aqua)
        // Only a window that has the keyboard shows which button Return is for.
        alert.window.becomeKey()
        guard let view = alert.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
