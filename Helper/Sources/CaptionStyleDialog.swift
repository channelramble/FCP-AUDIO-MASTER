import AppKit

/// The fonts of this Mac, as the caption window offers them: families, and the styles of each.
enum CaptionFonts {
    struct Face: Equatable {
        /// The PostScript name, which is what Final Cut's titles store.
        var name: String
        /// The style within its family, as "Bold".
        var style: String
        var weight: Int
    }

    static func families() -> [String] {
        NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func faces(of family: String) -> [Face] {
        (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { member in
            guard member.count >= 3, let name = member[0] as? String, let style = member[1] as? String else { return nil }
            return Face(name: name, style: style, weight: (member[2] as? NSNumber)?.intValue ?? 5)
        }
    }

    static func installed(_ name: String) -> Bool { NSFont(name: name, size: 12) != nil }

    /// The family a font belongs to, and its style there. Nil when it is not on this Mac.
    static func place(of name: String) -> (family: String, style: String)? {
        guard let font = NSFont(name: name, size: 12), let family = font.familyName else { return nil }
        let style = faces(of: family).first { $0.name == name }?.style ?? font.displayName ?? name
        return (family, style)
    }

    /// The name people know a font by, as "SF Pro Display Bold". One that is not on this Mac has only its PostScript
    /// name to go by, except for the captions' own.
    static func displayName(_ name: String) -> String {
        NSFont(name: name, size: 12)?.displayName ?? (name == CaptionStyle.titleFont ? "SF Pro Display Bold" : name)
    }

    /// What to say under a font that is chosen and not on this Mac.
    static func missingNote(_ name: String, standardInstalled: Bool = installed(CaptionStyle.titleFont)) -> String {
        if name == CaptionStyle.titleFont { return "SF Pro is not on this Mac, so Final Cut shows captions in a font of its own choice. Choose a font here, or install SF Pro from developer.apple.com/fonts." }
        if standardInstalled { return "This font is not on this Mac. Captions get SF Pro Display Bold until it is installed, or another is chosen." }
        return "This font is not on this Mac, and neither is SF Pro, which captions get instead. Choose another."
    }

    /// The face of a family to switch to from another: the same style if it has one, else the nearest weight, upright
    /// before italic.
    static func nearest(to face: Face?, in faces: [Face]) -> Face? {
        guard let face else { return faces.first { $0.style == "Bold" } ?? faces.first }
        if let same = faces.first(where: { $0.style == face.style }) { return same }
        return faces.min { a, b in
            let da = abs(a.weight - face.weight) * 2 + (a.style.localizedCaseInsensitiveContains("italic") ? 1 : 0)
            let db = abs(b.weight - face.weight) * 2 + (b.style.localizedCaseInsensitiveContains("italic") ? 1 : 0)
            return da < db
        }
    }

    /// The style in words, for a message: "SF Pro Display Bold, 100 %".
    static func describe(_ style: CaptionStyle) -> String {
        "\(displayName(style.font ?? CaptionStyle.titleFont)), \(style.size) %"
    }

    /// The style new captions really get, for `--check`: a chosen font that has gone from this Mac gives way to the
    /// title's own. Names every font that is missing.
    static func inUse(_ style: CaptionStyle, installed: (String) -> Bool = CaptionFonts.installed) -> String {
        var used = style, missing = [String]()
        if let font = style.font, !installed(font) { missing.append(font); used.font = nil }
        let font = used.font ?? CaptionStyle.titleFont
        if !installed(font) { missing.append(displayName(font)) }
        return describe(used) + (missing.isEmpty ? "" : " (not on this Mac: \(missing.joined(separator: ", ")))")
    }
}

/// A caption as it will look: white words with a black outline, in straight quotes, on a dark frame.
final class CaptionPreview: NSView {
    var font = CaptionStyle.titleFont { didSet { needsDisplay = true } }
    var size = 100 { didSet { needsDisplay = true } }
    var sample = "\"Here's how your captions look\""

    var rendered: String { CaptionLayout(font: font, size: size, share: 1).wrapped(sample) }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.16, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let area = bounds.insetBy(dx: 12, dy: 8), wordsToShow = rendered
        func text(_ points: CGFloat) -> NSAttributedString {
            let face = NSFont(name: font, size: points) ?? NSFont.boldSystemFont(ofSize: points)
            return NSAttributedString(string: wordsToShow, attributes: [
                .font: face, .foregroundColor: NSColor.white, .strokeColor: NSColor.black, .strokeWidth: -7, .paragraphStyle: paragraph,
            ])
        }
        // Sizes in proportion, as long as the words fit the frame. A very large size is shown as large as fits.
        // The preview represents the title's safe text width, not the whole image.
        var points = max(8, (area.width - 6) * CaptionLayout.standardPoints / CaptionLayout.lineWidth * CGFloat(size) / 100)
        var words = text(points)
        while points > 8, words.boundingRect(with: NSSize(width: area.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height > area.height {
            points -= 1
            words = text(points)
        }
        let needed = words.boundingRect(with: area.size, options: [.usesLineFragmentOrigin, .usesFontLeading])
        // Near the bottom, as captions sit.
        let top = max(area.minY, area.maxY - ceil(needed.height) - 4)
        words.draw(with: NSRect(x: area.minX, y: top, width: area.width, height: area.maxY - top), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

/// The window Customize Captions opens for the look of new captions and optional review of their wording.
@MainActor
enum CaptionStyleDialog {
    /// A spelling is applied to a single recognized word. Keep the editor separate from the saved dictionary
    /// so that both Cancel buttons work, including after several visits from Customize Captions.
    @MainActor final class SpellingEditor: NSObject, NSTextFieldDelegate {
        final class Document: NSView { override var isFlipped: Bool { true } }
        @MainActor final class Row {
            let heard = NSTextField(), replacement = NSTextField()
            let arrow = NSImageView(), remove = NSButton()
            var views: [NSView] { [heard, arrow, replacement, remove] }
            let original: (key: String, value: String)?
            init(_ entry: (key: String, value: String)?) {
                original = entry
                heard.stringValue = entry?.key ?? ""
                replacement.stringValue = entry?.value ?? ""
                heard.placeholderString = "airpods"
                replacement.placeholderString = "AirPods"
                for field in [heard, replacement] {
                    field.bezelStyle = .roundedBezel
                    field.maximumNumberOfLines = 1
                    field.usesSingleLineMode = true
                    field.cell?.isScrollable = true
                }
                arrow.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)
                arrow.contentTintColor = .secondaryLabelColor
                remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove spelling")
                remove.isBordered = false
                remove.toolTip = "Remove spelling"
            }
        }

        let alert = NSAlert()
        let document = Document()
        let scroll = NSScrollView()
        let add = NSButton(title: "Add Spelling", target: nil, action: nil)
        let message = NSTextField(labelWithString: "")
        private(set) var rows = [Row]()
        private let height: CGFloat = 34
        private var done: NSButton { alert.buttons[0] }

        init(_ entries: [String: String]) {
            super.init()
            alert.messageText = "Caption Spellings"
            alert.informativeText = "Match one word, ignoring case. The replacement can be a phrase. Choose Save in Customize Captions to keep your changes."
            alert.addButton(withTitle: "Done")
            alert.addButton(withTitle: "Cancel")
            let panel = NSView(frame: NSRect(x: 0, y: 0, width: 446, height: 270))
            for (title, x) in [("Heard as", 12), ("Show in captions", 195)] {
                let label = NSTextField(labelWithString: title)
                label.font = .systemFont(ofSize: 12, weight: .semibold)
                label.frame = NSRect(x: x, y: 250, width: 160, height: 18)
                panel.addSubview(label)
            }
            scroll.frame = NSRect(x: 0, y: 36, width: 446, height: 210)
            scroll.borderType = .bezelBorder
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.backgroundColor = .controlBackgroundColor
            scroll.documentView = document
            panel.addSubview(scroll)
            add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            add.imagePosition = .imageLeading
            add.target = self
            add.action = #selector(appendRow)
            add.frame = NSRect(x: 0, y: 0, width: 130, height: 28)
            panel.addSubview(add)
            message.frame = NSRect(x: 138, y: 0, width: 308, height: 31)
            message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            message.maximumNumberOfLines = 2
            message.lineBreakMode = .byWordWrapping
            panel.addSubview(message)
            alert.accessoryView = panel
            for entry in entries.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) { append(Row(entry)) }
            if rows.isEmpty { append(Row(nil)) }
            arrange()
            alert.window.initialFirstResponder = rows.first?.heard
        }

        private func append(_ row: Row) {
            for field in [row.heard, row.replacement] { field.delegate = self }
            row.remove.target = self
            row.remove.action = #selector(removeRow(_:))
            for view in row.views { document.addSubview(view) }
            rows.append(row)
        }

        private func arrange() {
            document.frame = NSRect(x: 0, y: 0, width: 425, height: max(scroll.contentSize.height, CGFloat(rows.count) * height + 6))
            for (index, row) in rows.enumerated() {
                let y = CGFloat(index) * height + 8
                row.heard.frame = NSRect(x: 7, y: y, width: 158, height: 24)
                row.arrow.frame = NSRect(x: 169, y: y, width: 18, height: 24)
                row.replacement.frame = NSRect(x: 191, y: y, width: 201, height: 24)
                row.remove.frame = NSRect(x: 396, y: y, width: 27, height: 24)
                row.heard.setAccessibilityLabel("Heard as, row \(index + 1)")
                row.replacement.setAccessibilityLabel("Show in captions, row \(index + 1)")
                row.remove.setAccessibilityLabel("Remove spelling, row \(index + 1)")
            }
            alert.window.recalculateKeyViewLoop()
            validate()
        }

        @objc func appendRow() {
            let row = Row(nil)
            append(row)
            arrange()
            document.scrollToVisible(row.heard.frame.insetBy(dx: 0, dy: -5))
            alert.window.makeFirstResponder(row.heard)
        }

        @objc func removeRow(_ sender: NSButton) {
            guard let index = rows.firstIndex(where: { $0.remove === sender }) else { return }
            alert.window.makeFirstResponder(nil)
            for view in rows.remove(at: index).views { view.removeFromSuperview() }
            arrange()
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            // Misspelled words are intentional here. This field editor belongs to the spelling window.
            if let editor = field.currentEditor() as? NSTextView {
                editor.isAutomaticSpellingCorrectionEnabled = false
                editor.isAutomaticQuoteSubstitutionEnabled = false
                editor.isAutomaticDashSubstitutionEnabled = false
                editor.isAutomaticTextReplacementEnabled = false
            }
            document.scrollToVisible(field.frame.insetBy(dx: 0, dy: -5))
        }

        func controlTextDidChange(_ obj: Notification) { validate() }

        /// Keep each untouched entry exactly as the editor stored it, including older entries from Terminal.
        /// New keys use the same case and apostrophe rules as the caption formatter.
        @discardableResult func validate() -> [String: String]? {
            func key(_ word: String) -> String {
                word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "’", with: "'")
            }
            func reject(_ text: String, editing: Bool = true) -> [String: String]? {
                message.stringValue = text
                message.textColor = editing ? .systemRed : .secondaryLabelColor
                done.isEnabled = false
                add.isEnabled = false
                return nil
            }
            var result = [String: String]()
            let counts = Dictionary(grouping: rows, by: { key($0.heard.stringValue) })
            for (index, row) in rows.enumerated() {
                let heard = row.heard.stringValue, wanted = row.replacement.stringValue
                if let old = row.original, old.key == heard && old.value == wanted {
                    result[heard] = wanted
                    continue
                }
                let word = key(heard), replacement = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
                if word.isEmpty && replacement.isEmpty {
                    return reject("Fill in both fields or remove this row.", editing: false)
                }
                let at = "Row \(index + 1). "
                guard word.range(of: #"^[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:[-'][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*$"#, options: .regularExpression) != nil else {
                    return reject(at + "Enter one word. Hyphens and apostrophes can go inside it.")
                }
                guard counts[word]?.count == 1 else { return reject(at + "This word is already in the list.") }
                guard replacement.contains(where: { $0.isLetter || $0.isNumber }),
                      replacement.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                    return reject(at + "Enter a word or phrase on one line for the caption.")
                }
                result[row.original?.key == heard ? heard : word] = replacement
            }
            done.isEnabled = true
            add.isEnabled = true
            message.textColor = .secondaryLabelColor
            message.stringValue = rows.isEmpty ? "Save in Customize Captions to remove all spellings." : ""
            return result
        }
    }

    /// The controls of the window, kept alive with it.
    @MainActor
    final class Choice: NSObject {
        let family = NSPopUpButton(frame: .zero, pullsDown: false)
        let face = NSPopUpButton(frame: .zero, pullsDown: false)
        let size = NSPopUpButton(frame: .zero, pullsDown: false)
        let reviewer = NSPopUpButton(frame: .zero, pullsDown: false)
        let privacy = NSTextField(wrappingLabelWithString: "")
        let preview = CaptionPreview(frame: NSRect(x: 0, y: 0, width: 380, height: 120))
        let note = NSTextField(labelWithString: "")
        let spellings = NSButton(title: "Spellings…", target: nil, action: nil)
        let spellingSummary = NSTextField(labelWithString: "")
        private let stored = UserDefaults.standard.object(forKey: "captionSpellings")
        private var pending: [String: String]?
        var spellingList: [String: String]? {
            if let pending { return pending }
            if let stored { return stored as? [String: String] }
            return [:]
        }

        func updateSpellingSummary() {
            guard let list = spellingList else {
                spellings.isEnabled = false
                spellingSummary.stringValue = "The existing spelling list could not be read."
                return
            }
            let changed = list != (stored as? [String: String] ?? [:])
            if list.isEmpty {
                spellingSummary.stringValue = changed ? "Save to remove all spellings." : "Set how names and terms appear."
            } else {
                let count = list.count == 1 ? "1 custom spelling" : "\(list.count) custom spellings"
                spellingSummary.stringValue = changed ? count + " (unsaved)" : count
            }
        }

        @objc func editSpellings() {
            guard let list = spellingList else { return }
            let editor = SpellingEditor(list)
            stage(editor, response: editor.alert.answer())
        }

        func stage(_ editor: SpellingEditor, response: NSApplication.ModalResponse) {
            guard response == .alertFirstButtonReturn, spellingList != nil, let proposed = editor.validate() else { return }
            pending = proposed
            updateSpellingSummary()
        }

        func saveSpellings() {
            guard let pending, pending != (stored as? [String: String] ?? [:]) else { return }
            if pending.isEmpty { UserDefaults.standard.removeObject(forKey: "captionSpellings") }
            else { UserDefaults.standard.set(pending, forKey: "captionSpellings") }
            CaptionBuilder.spellings = pending
        }

        var faces = [CaptionFonts.Face]()
        /// A font that is chosen but not on this Mac. It stays chosen until another is picked.
        var missing: String?

        var font: String? {
            if let missing, family.indexOfSelectedItem == 0, family.itemArray.first?.representedObject as? String == missing { return missing }
            let index = face.indexOfSelectedItem
            return faces.indices.contains(index) ? faces[index].name : nil
        }

        var percent: Int { size.selectedItem?.tag ?? 100 }

        var selectedReviewer: CaptionReviewer {
            reviewer.selectedItem?.representedObject as? CaptionReviewer ?? .off
        }

        func fill(_ style: CaptionStyle) {
            let name = style.font ?? CaptionStyle.titleFont
            family.removeAllItems()
            let families = CaptionFonts.families()
            family.addItems(withTitles: families)
            if let place = CaptionFonts.place(of: name) {
                if family.item(withTitle: place.family) == nil { family.insertItem(withTitle: place.family, at: 0) }
                family.selectItem(withTitle: place.family)
                fillFaces(keeping: CaptionFonts.faces(of: place.family).first { $0.name == name })
            } else {
                // The chosen font is not on this Mac. Say so, and keep it until another is picked.
                missing = name
                family.insertItem(withTitle: "\(CaptionFonts.displayName(name)) (not installed)", at: 0)
                family.item(at: 0)?.representedObject = name
                family.selectItem(at: 0)
                faces = []
                face.removeAllItems()
                face.isEnabled = false
            }
            size.removeAllItems()
            for percent in CaptionStyle.sizes {
                size.addItem(withTitle: percent == 100 ? "100 % (standard)" : "\(percent) %")
                size.lastItem?.tag = percent
            }
            if size.selectItem(withTag: style.size) == false {
                size.addItem(withTitle: "\(style.size) %")
                size.lastItem?.tag = style.size
                size.selectItem(withTag: style.size)
            }
            reviewer.removeAllItems()
            let saved = CaptionReviewer.saved
            for option in CaptionReviewer.allCases {
                reviewer.addItem(withTitle: option.title)
                reviewer.lastItem?.representedObject = option
                if option == saved { reviewer.select(reviewer.lastItem) }
            }
            update()
        }

        func fillFaces(keeping previous: CaptionFonts.Face?) {
            guard let title = family.titleOfSelectedItem else { return }
            faces = CaptionFonts.faces(of: title)
            face.removeAllItems()
            face.addItems(withTitles: faces.map(\.style))
            face.isEnabled = !faces.isEmpty
            if let keep = CaptionFonts.nearest(to: previous, in: faces), let index = faces.firstIndex(of: keep) { face.selectItem(at: index) }
        }

        func update() {
            preview.font = font ?? CaptionStyle.titleFont
            preview.size = percent
            switch selectedReviewer {
            case .off:
                privacy.stringValue = "Generate Quoted Captions keeps dialogue on this Mac. Editing Assistant uses the provider you choose for each edit."
            case .claude, .chatGPT:
                let who = selectedReviewer == .claude ? "Claude" : "ChatGPT"
                privacy.stringValue = "Review sends captions and alternate transcripts to \(who). Audio and video stay here. This can take minutes and use quota. Matching edits also use this review effort."
            }
            if let missing, font == missing {
                note.stringValue = CaptionFonts.missingNote(missing)
            } else if let font, !CaptionFonts.installed(font) {
                note.stringValue = "This font is not on this Mac."
            } else {
                note.stringValue = "Captions already in your projects keep their font. To change one, use the Text inspector."
            }
        }

        @objc func familyChanged(_ sender: Any?) {
            if let missing, family.indexOfSelectedItem != 0 || family.itemArray.first?.representedObject as? String != missing {
                // Something else was picked: the missing font goes from the list.
                if family.itemArray.first?.representedObject as? String == missing {
                    let picked = family.titleOfSelectedItem
                    family.removeItem(at: 0)
                    if let picked { family.selectItem(withTitle: picked) }
                }
                self.missing = nil
            }
            let index = face.indexOfSelectedItem
            fillFaces(keeping: faces.indices.contains(index) ? faces[index] : nil)
            update()
        }

        @objc func changed(_ sender: Any?) { update() }
    }

    /// Asks for the caption style. Returns the one chosen, the standard one for Use Default, or nil when cancelled.
    static func ask(_ current: CaptionStyle) -> CaptionStyle? {
        // The helper never takes the keyboard otherwise. For this one window it has to, and gives it back after.
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.setActivationPolicy(.accessory)
        defer {
            NSApp.setActivationPolicy(.prohibited)
            _ = previous?.activate(options: [])
        }
        let (alert, choice) = screen(current)
        NSApp.activate(ignoringOtherApps: true)
        return result(alert.answer(), choice: choice)
    }

    /// Changing a menu never opts the user in. Only Save can enable review.
    static func result(_ response: NSApplication.ModalResponse, choice: Choice) -> CaptionStyle? {
        switch response {
        case .alertFirstButtonReturn:
            choice.saveSpellings()
            CaptionReviewer.saved = choice.selectedReviewer
            return CaptionStyle(font: choice.font, size: choice.percent)
        case .alertThirdButtonReturn:
            CaptionReviewer.saved = .off
            return CaptionStyle()
        default: return nil
        }
    }

    static func screen(_ current: CaptionStyle) -> (NSAlert, Choice) {
        let alert = NSAlert()
        alert.messageText = "Customize Captions"
        alert.informativeText = "Settings for Generate Quoted Captions."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use Default")
        let choice = Choice()
        for (popup, action) in [(choice.family, #selector(Choice.familyChanged(_:))), (choice.face, #selector(Choice.changed(_:))), (choice.size, #selector(Choice.changed(_:)))] {
            popup.target = choice
            popup.action = action
            popup.widthAnchor.constraint(equalToConstant: 300).isActive = true
        }
        choice.preview.translatesAutoresizingMaskIntoConstraints = false
        choice.preview.widthAnchor.constraint(equalToConstant: 380).isActive = true
        choice.preview.heightAnchor.constraint(equalToConstant: 120).isActive = true
        choice.reviewer.setAccessibilityLabel("AI review")
        choice.reviewer.widthAnchor.constraint(equalToConstant: 300).isActive = true
        choice.reviewer.target = choice
        choice.reviewer.action = #selector(Choice.changed(_:))
        let privacy = choice.privacy
        // Keep the alert stable when the explanation changes after choosing a provider.
        privacy.heightAnchor.constraint(equalToConstant: 42).isActive = true
        for note in [choice.note, privacy] {
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            note.textColor = .secondaryLabelColor
            note.preferredMaxLayoutWidth = 380
            note.lineBreakMode = .byWordWrapping
            note.maximumNumberOfLines = 0
        }
        choice.spellings.target = choice
        choice.spellings.action = #selector(Choice.editSpellings)
        choice.spellingSummary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        choice.spellingSummary.textColor = .secondaryLabelColor
        choice.updateSpellingSummary()
        let spellingRow = NSStackView(views: [choice.spellings, choice.spellingSummary])
        spellingRow.spacing = 10
        choice.fill(current)
        func label(_ text: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.alignment = .right
            return field
        }
        let grid = NSGridView(views: [
            [label("Font:"), choice.family],
            [label("Style:"), choice.face],
            [label("Size:"), choice.size],
            [choice.preview, NSGridCell.emptyContentView],
            [choice.note, NSGridCell.emptyContentView],
            [label("AI review:"), choice.reviewer],
            [privacy, NSGridCell.emptyContentView],
            [spellingRow, NSGridCell.emptyContentView],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 6
        grid.column(at: 0).xPlacement = .trailing
        for row in [3, 4, 6, 7] {
            grid.mergeCells(inHorizontalRange: NSRange(location: 0, length: 2), verticalRange: NSRange(location: row, length: 1))
            grid.cell(atColumnIndex: 0, rowIndex: row).xPlacement = row == 3 ? .center : .leading
        }
        grid.row(at: 3).topPadding = 6
        grid.row(at: 5).topPadding = 6
        grid.setFrameSize(grid.fittingSize)
        alert.accessoryView = grid
        // The alert keeps the controls alive for as long as it is up.
        objc_setAssociatedObject(alert, "choice", choice, .OBJC_ASSOCIATION_RETAIN)
        alert.window.initialFirstResponder = choice.family
        return (alert, choice)
    }

    /// Saves a picture of the window without showing it. For checking how it looks on a Mac with nobody at it.
    static func picture(_ style: CaptionStyle, to url: URL) -> Bool {
        let (alert, _) = screen(style)
        alert.window.appearance = NSAppearance(named: .aqua)
        alert.layout()
        guard let view = alert.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
