import AppKit

/// What the editor chose in the window an edit starts with.
struct EditOptions: Equatable, Codable {
    var mind = EditJudge.Mind.own
    /// A copy of the best moment at the very start.
    var opening = true
    /// Set every voice to one level, as Balance Project Audio does.
    var balance = true
    var levels = BalanceLevels()
    /// What goes stays in the timeline, switched off, so that V brings it back.
    var leaveCuts = false
    /// Captions for voices that are hard to hear.
    var captions = false
    /// Show the picks in a window before the project is made (`ReviewWindow`).
    var review = true
    /// A word to whoever decides, about this one video.
    var note = ""
    /// Not a new cut but one that is there already, with what the editor had made of it: the `id` of those picks.
    var opens: URL?

    /// Who decided in the last edit of this kind. Each kind has its own answer: an Edit Vlog has to ask somebody, and until this
    /// was kept apart, whoever keeps their tech videos on this Mac found Claude chosen the next time.
    static func last(_ style: EditStyle, in defaults: UserDefaults = .standard) -> EditJudge.Mind? {
        defaults.string(forKey: "edit.\(style.rawValue).mind").flatMap(EditJudge.Mind.init)
    }

    /// The choices of the last edit of this kind. The levels and the note start afresh every time: the levels because the
    /// author wants to see -5.5 and -4 at the start of every job, the note because it is about one video. `picks` are those of this very
    /// video, if there are any: with them the job goes on, and its levels with it.
    static func remembered(_ style: EditStyle, minds: [EditJudge.Mind], picks: EditReviews.Last? = nil, in defaults: UserDefaults = .standard) -> EditOptions {
        var options = EditOptions()
        if let picks, picks.isOwn, let levels = picks.levels { options.levels = levels }
        func flag(_ name: String, _ standard: Bool) -> Bool { defaults.object(forKey: "edit.\(style.rawValue).\(name)") as? Bool ?? standard }
        options.mind = last(style, in: defaults).flatMap { minds.contains($0) ? $0 : nil } ?? minds.first ?? .own
        options.opening = flag("opening", true)
        options.balance = flag("balance", true)
        // Out with friends, what stays is a matter of taste far more than at the desk, so everything stays within reach.
        options.leaveCuts = flag("leaveCuts", style == .vlog)
        options.captions = style == .vlog && flag("captions", true)
        options.review = flag("review", true)
        return options
    }

    /// Whether whoever is offered only stands in for somebody who cannot be asked today: the one who decided the last time or, the first
    /// time, one who would have come before.
    static func isStandIn(_ offered: EditJudge.Mind, _ style: EditStyle, standings: [EditJudge.Mind: EditJudge.Standing], in defaults: UserDefaults = .standard) -> Bool {
        if let last = last(style, in: defaults) { return last != offered }
        return [EditJudge.Mind.claude, .codex].prefix { $0 != offered }.contains { standings[$0]?.trouble != nil }
    }

    /// `mind` is false when nobody has chosen who decides. A single evening on which Claude Code was signed out made “This Mac only” the
    /// choice of every evening after it.
    func remember(_ style: EditStyle, mind isChosen: Bool = true, in defaults: UserDefaults = .standard) {
        if isChosen { defaults.set(mind.rawValue, forKey: "edit.\(style.rawValue).mind") }
        for (name, value) in [("opening", opening), ("balance", balance), ("leaveCuts", leaveCuts), ("review", review)] + (style == .vlog ? [("captions", captions)] : []) { defaults.set(value, forKey: "edit.\(style.rawValue).\(name)") }
    }
}

/// The window an edit starts with.
@MainActor
enum EditDialog {
    /// What the window says about the selection.
    struct Subject {
        var name: String
        var clips: Int
        var seconds: Double
        /// The whole timeline, or only what was selected.
        var isWhole: Bool
        var left: [(what: String, count: Int)]
        /// A guess at how long it will take, in seconds.
        var takes: Double
        /// The cuts that can be opened again, the last one first.
        var picks = [EditReviews.Last]()
        /// "the file of IMG_1": without it there can be no new cut. The picks may do without it.
        var missing: String?
    }

    /// Asks. Nil when the editor cancels.
    static func ask(_ style: EditStyle, _ subject: Subject, minds: [EditJudge.Mind]) -> EditOptions? {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.setActivationPolicy(.accessory)
        defer {
            NSApp.setActivationPolicy(.prohibited)
            _ = previous?.activate(options: [])
        }
        var options = EditOptions.remembered(style, minds: minds, picks: subject.picks.first), message: String?
        let offered = options.mind
        while true {
            let screen = Screen(style, subject, options, minds: minds, offered: offered, message: message)
            NSApp.activate(ignoringOtherApps: true)
            let answer = screen.alert.answer(), isAgain = answer == screen.again
            guard isAgain || answer == screen.edit else { return nil }
            (options, message) = screen.read(options, opens: isAgain)
            guard message == nil else { continue }
            // Nobody is asked about picks that are there, so nothing was chosen with them.
            if !isAgain { options.remember(style, mind: options.mind != offered || !EditOptions.isStandIn(offered, style, standings: EditJudge.standings)) }
            return options
        }
    }

    // MARK: Words

    /// Who gets to see what. `isMetered` when an API key pays for every question: Claude's answers cost between a quarter and
    /// nine tenths of a dollar, for up to two hours of footage, and reading captions over costs as much again.
    static func explain(_ mind: EditJudge.Mind, isMetered: Bool = false) -> String {
        guard mind != .own else { return "Nothing leaves this Mac. Rules learned from finished videos choose no teaser, read no note, and leave more to fix by hand than Claude or ChatGPT." }
        let goes = "What was said, the names of the clips and your note go to \(mind.service) as text, through \(mind.program) on this Mac. Sound and picture stay here."
        return goes + (isMetered ? " An API key pays for it\(mind == .claude ? ", up to two dollars for a long shoot" : "")." : "")
    }

    /// What to do about a tool that is on this Mac and cannot be asked. Said when it decided the last time, or when there is
    /// no other to ask. Where there is none at all, one sentence says what they are called: it stands under the one about
    /// Claude and ChatGPT, and nothing else in the window tells how to get them.
    static func advice(minds: [EditJudge.Mind], last: EditJudge.Mind?, standings: [EditJudge.Mind: EditJudge.Standing]) -> String? {
        let isAlone = !minds.contains { $0 != .own }
        let told = [EditJudge.Mind.claude, .codex].filter { !minds.contains($0) && (isAlone || $0 == last) }.compactMap { standings[$0]?.trouble?.errorDescription }
        guard told.isEmpty else { return told.joined(separator: " ") }
        return isAlone ? "To have one of them decide, install Claude Code or Codex and sign in." : nil
    }

    /// Beside the name of a tool that cannot be asked.
    static func short(_ trouble: EditJudge.Trouble) -> String {
        switch trouble.kind {
        case .sign: return "not signed in"
        case .update: return "too old"
        default: return "does not start"
        }
    }

    /// A project's name can be as long as anybody likes, and the window would grow with it.
    static func shortened(_ name: String, to longest: Int = 80) -> String {
        name.count <= longest ? name : name.prefix(longest / 2).trimmingCharacters(in: .whitespaces) + "…" + name.suffix(longest / 2).trimmingCharacters(in: .whitespaces)
    }

    static func describe(_ style: EditStyle, _ subject: Subject) -> String {
        if let missing = subject.missing { return "Could not find \(missing), so there can be no new cut of \(subject.isWhole ? "this timeline" : "this selection"). The picks can still be opened." }
        var text = "\(subject.isWhole ? "The whole timeline" : "The selection"): \(MixReport.count(subject.clips, "clip")), \(EditReport.clock(subject.seconds)). The cut becomes a new project, “\(shortened(subject.name))”. This one stays as it is."
        if !subject.left.isEmpty { text += "\nNot taken over: \(subject.left.map { EditShoot.count($0.count, $0.what) }.joined(separator: ", "))." }
        let minutes = Int((subject.takes / 60).rounded(.up))
        return text + "\nTakes about \(MixReport.count(max(1, minutes), "minute")). You can go on working meanwhile."
    }

    private static func time(_ last: EditReviews.Last) -> String { last.date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US")).month(.abbreviated).day().hour().minute()) }

    /// One of several, in the list to choose from. `isCut` when they are of what the open project came to, and not of the footage.
    static func named(_ last: EditReviews.Last, isCut: Bool = false) -> String {
        let when = last.state == nil ? time(last) : last.found == .made ? "As in this project" : last.made.map { "As in “\(shortened($0, to: 40))”" } ?? "As of \(time(last))"
        return "\(when), \(EditReport.clock(last.seconds)) long, \(last.changes > 0 ? MixReport.count(last.changes, "change") : "as it was picked")\(isCut ? ", a cut of this cut" : "")"
    }

    /// What it says about a cut that is still there: of the same clips, the one the open project was made of, or one of its other clips.
    static func describe(_ last: EditReviews.Last) -> String {
        let date = time(last), it = (last.changes > 0 ? "\(MixReport.count(last.changes, "change")), " : "") + "\(EditReport.clock(last.seconds)) long"
        if last.isStuck { return "The window with the picks from \(date) closed by itself twice. This time the project is made from them as they are, without it: \(it)." }
        switch last.found {
        case .footage: return (last.changes > 0 ? "You looked over the picks for these clips on \(date): \(it)." : "The picks for these clips from \(date) are still here: \(it).") + " Opening them again needs no listening and asks nobody."
        case .made: return (last.isAhead ? "You changed the picks of this project on \(date): \(it)." : "This project was made from picks that are still here: \(it).") + " Opening them makes a new project and leaves this one as it is."
        case .clips: return "There are picks from \(date) with these clips in them: \(it)."
        case .project: return "There are picks from \(date) for other clips of this project: \(it)."
        }
    }

    /// What a new cut is called beside the picks that are there. In a project that was made of picks it would cut what is left there, and
    /// not the footage once more.
    static func new(beside picks: EditReviews.Last?) -> String { picks?.found == .made ? "Edit This Project" : picks?.found == .footage ? "Edit from Scratch" : "Edit" }

    /// Said when somebody has typed a note and opens the picks that are there.
    static func unread(beside picks: EditReviews.Last?) -> String { "A note is for a new cut, and these picks are there already. Choose \(new(beside: picks)) to have it followed, or clear it to open the picks." }

    // MARK: The window

    /// The window itself: an alert with the choices under the text.
    @MainActor
    final class Screen: NSObject, NSTextFieldDelegate {
        let alert = NSAlert()
        /// Which of the picks are opened again, when there are several.
        let picks = NSPopUpButton()
        private let subject: Subject, began: EditJudge.Mind
        let popup = NSPopUpButton(), speech: NSTextField, limit: NSTextField, note = NSTextField(string: "")
        let opening: NSButton, balance: NSButton, leave: NSButton, captions: NSButton, review: NSButton
        /// What the alert says when the editor wants a new cut, and when the last picks are to be opened again.
        let edit: NSApplication.ModalResponse, again: NSApplication.ModalResponse?
        private let minds: [EditJudge.Mind]
        private let standings: [EditJudge.Mind: EditJudge.Standing]
        private let explanation = NSTextField(wrappingLabelWithString: "")
        /// What stands in the empty note field.
        private let example: String
        private static let width: CGFloat = 430

        /// `offered` is who was to decide when the window came up first. It comes up again when a level is wrong.
        init(_ style: EditStyle, _ subject: Subject, _ options: EditOptions, minds: [EditJudge.Mind], offered: EditJudge.Mind? = nil, last: EditJudge.Mind? = nil, standings: [EditJudge.Mind: EditJudge.Standing] = EditJudge.standings, message: String?) {
            (self.minds, self.standings, self.subject, began) = (minds, standings, subject, offered ?? options.mind)
            let kept = subject.picks.first
            example = "Optional, for example: keep the whole \(style == .vlog ? "talk at the bus stop" : "battery test")"
            func box(_ title: String, _ on: Bool) -> NSButton {
                let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
                button.state = on ? .on : .off
                return button
            }
            func number(_ value: Double, _ name: String) -> NSTextField {
                let field = NSTextField(string: String(format: "%g", value))
                field.alignment = .right
                field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
                field.widthAnchor.constraint(equalToConstant: 48).isActive = true
                // What stands beside a field on the screen is not said when VoiceOver comes to it.
                field.setAccessibilityLabel(name)
                return field
            }
            // Picks that are there have their teaser already, and a window to change it in.
            opening = box("Open with a teaser from the video, in black and white" + (kept == nil ? "" : " (new cut)"), options.opening)
            balance = box("Balance voices:", options.balance)
            leave = box("Leave the cut parts in the timeline, switched off (V for on)", options.leaveCuts)
            captions = box("Caption voices that are hard to hear", options.captions)
            review = box("Show me the picks before the project is made", options.review)
            speech = number(options.levels.speech, "Speech level in dB")
            limit = number(options.levels.limit, "Highest level in dB")
            // Picks of other clips are only offered, unless there is nothing else.
            let isFirst = kept?.isOwn == true || (kept != nil && subject.missing != nil)
            (edit, again) = (isFirst ? .alertSecondButtonReturn : .alertFirstButtonReturn, kept.map { _ in isFirst ? .alertFirstButtonReturn : .alertSecondButtonReturn })
            super.init()

            alert.messageText = style.title
            // What is wrong comes first. What the window is about still stands there.
            alert.informativeText = [message, kept.map(EditDialog.describe), EditDialog.describe(style, subject)].compactMap { $0 }.joined(separator: "\n\n")
            if isFirst { alert.addButton(withTitle: "Open Last Picks") }
            alert.addButton(withTitle: EditDialog.new(beside: kept)).isEnabled = !minds.isEmpty && subject.missing == nil
            if kept != nil, !isFirst { alert.addButton(withTitle: "Open Those Picks") }
            alert.addButton(withTitle: "Cancel")

            for mind in minds { popup.addItem(withTitle: mind.title) }
            // One that is on this Mac and cannot be asked is shown with the reason, or it would seem not to have been found.
            popup.autoenablesItems = false
            for mind in [EditJudge.Mind.claude, .codex] where !minds.contains(mind) {
                guard let trouble = standings[mind]?.trouble else { continue }
                popup.addItem(withTitle: "\(mind.title), \(EditDialog.short(trouble))")
                popup.lastItem?.isEnabled = false
            }
            popup.selectItem(at: minds.firstIndex(of: options.mind) ?? 0)
            popup.target = self
            popup.action = #selector(changed)
            popup.setAccessibilityLabel("What stays is decided by")
            func small(_ label: NSTextField) {
                label.font = .systemFont(ofSize: 11)
                label.textColor = .secondaryLabelColor
                label.isSelectable = false
                label.preferredMaxLayoutWidth = Self.width
            }
            small(explanation)
            note.stringValue = options.note
            note.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            // Two lines, so that a wish of some length can be read over before it goes out.
            note.usesSingleLineMode = false
            note.cell?.wraps = true
            note.cell?.isScrollable = false
            note.heightAnchor.constraint(equalToConstant: 38).isActive = true
            note.setAccessibilityLabel("Note about this video")
            note.delegate = self
            balance.target = self
            balance.action = #selector(changed)

            func row(_ views: [NSView]) -> NSStackView {
                let row = NSStackView(views: views)
                row.orientation = .horizontal
                row.alignment = .firstBaseline
                row.spacing = 6
                return row
            }
            func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }
            var rows: [NSView] = [row([label("What stays is decided by"), popup]), explanation]
            if subject.missing == nil, let advice = EditDialog.advice(minds: minds, last: last ?? EditOptions.last(style), standings: standings) {
                let line = NSTextField(wrappingLabelWithString: advice)
                small(line)
                rows.append(line)
            }
            if subject.picks.count > 1 {
                for last in subject.picks { picks.addItem(withTitle: EditDialog.named(last, isCut: last.found == .footage && kept?.found == .made)) }
                picks.selectItem(at: options.opens.flatMap { id in subject.picks.firstIndex { $0.id == id } } ?? 0)
                picks.setAccessibilityLabel("Picks to open")
                rows.insert(row([label("Picks to open:"), picks]), at: 0)
            }
            let head = rows.count
            rows += [opening, row([balance, label("speech"), speech, label("dB, nothing over"), limit, label("dB")]), leave]
            if style == .vlog { rows.append(captions) }
            rows += [review, label(kept == nil ? "Note about this video:" : "Note about this video, for a new cut:"), note]
            let stack = NSStackView(views: rows)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            let decides = subject.picks.count > 1 ? 1 : 0
            if decides > 0 { stack.setCustomSpacing(14, after: rows[0]) }
            stack.setCustomSpacing(3, after: rows[decides])
            stack.setCustomSpacing(14, after: rows[head - 1])
            stack.setCustomSpacing(14, after: rows[rows.count - 3])
            stack.setCustomSpacing(4, after: rows[rows.count - 2])
            stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            // The longest explanation sets the height, so that nothing jumps when another one is chosen.
            let heights = minds.map { mind in explanation.stringValue = explained(mind); return explanation.fittingSize.height }
            explanation.heightAnchor.constraint(greaterThanOrEqualToConstant: heights.max() ?? 0).isActive = true
            changed()
            stack.setFrameSize(stack.fittingSize)
            alert.accessoryView = stack
            // Only the levels can be wrong, or a note for which there is no new cut.
            alert.window.initialFirstResponder = note.isEnabled && (message == nil || message == EditDialog.unread(beside: kept)) ? note : speech
        }

        /// Whoever has typed a wish, or chosen somebody else to decide, wants a new cut: Return is for that one then.
        private func aim() {
            guard let again, alert.buttons.count == 3 else { return }
            let isNew = !minds.isEmpty && ((note.isEnabled && !typed.isEmpty) || mind != began), first = again == .alertFirstButtonReturn && !isNew ? 0 : again == .alertFirstButtonReturn ? 1 : 0
            for (index, button) in alert.buttons.prefix(2).enumerated() { button.keyEquivalent = index == first ? "\r" : "" }
        }

        func controlTextDidChange(_ notification: Notification) { aim() }

        private var typed: String { note.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

        private func explained(_ mind: EditJudge.Mind) -> String { EditDialog.explain(mind, isMetered: standings[mind]?.isMetered == true) }

        @objc private func changed() {
            explanation.stringValue = explained(mind)
            popup.setAccessibilityHelp(explanation.stringValue)
            for field in [speech, limit] { field.isEnabled = balance.state == .on }
            // The rules on this Mac do not know what is said, so they can neither pick a moment nor follow a wish. What was set
            // or typed stays, in case somebody else is chosen after all.
            for control in [opening, note] as [NSControl] { control.isEnabled = mind != .own && subject.missing == nil }
            popup.isEnabled = subject.missing == nil
            note.placeholderString = mind == .own ? "Only Claude or ChatGPT can follow a note" : example
            aim()
        }

        private var mind: EditJudge.Mind { minds.indices.contains(popup.indexOfSelectedItem) ? minds[popup.indexOfSelectedItem] : .own }

        /// The choices as they stand, and what is wrong with them in words. `opens` when the picks that are there are to be opened again.
        func read(_ before: EditOptions, opens: Bool = false) -> (EditOptions, String?) {
            var options = before
            options.mind = mind
            options.opening = opening.state == .on
            options.balance = balance.state == .on
            options.leaveCuts = leave.state == .on
            options.captions = captions.state == .on
            options.review = review.state == .on
            options.note = typed
            options.opens = opens ? subject.picks.indices.contains(picks.indexOfSelectedItem) ? subject.picks[picks.indexOfSelectedItem].id : subject.picks.first?.id : nil
            let (levels, problem) = LevelsDialog.read(speech: speech.stringValue, limit: limit.stringValue, before: before.levels)
            options.levels = levels
            // Nobody would read it.
            if opens, note.isEnabled, !typed.isEmpty { return (options, EditDialog.unread(beside: subject.picks.first)) }
            return (options, options.balance ? problem : nil)
        }
    }

    /// Saves a picture of the window without showing it. For checking how it looks on a Mac with no display to look at.
    static func picture(_ style: EditStyle, to url: URL, subject: Subject? = nil, options: EditOptions? = nil, minds: [EditJudge.Mind] = [.claude, .codex, .own], last: EditJudge.Mind? = nil,
                        standings: [EditJudge.Mind: EditJudge.Standing] = [:], message: String? = nil) -> Bool {
        let subject = subject ?? Subject(name: "Phones – \(style.title)", clips: 64, seconds: 4325, isWhole: true, left: [("title", 3), ("connected clip", 2)], takes: 720)
        let alert = Screen(style, subject, options ?? .remembered(style, minds: minds), minds: minds, last: last, standings: standings, message: message).alert
        // Light, so that the text shows on the picture's white ground.
        alert.window.appearance = NSAppearance(named: .aqua)
        alert.layout()
        guard let view = alert.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
