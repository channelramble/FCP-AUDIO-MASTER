import AppKit

/// What the editor chose in the window an edit starts with.
struct EditOptions: Equatable, Codable {
    var mind = EditJudge.Mind.own
    /// Which of its models, and how long it may think. Nil is what the tool and this program take by themselves. Picks that 3.5.0 has
    /// kept say nothing about either.
    var model: String?
    var effort: EditJudge.Effort?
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
    /// Not an edit yet: a tool has to be signed in or brought up to date first. The window comes back after that.
    var errand: EditJudge.Errand?
    /// Who was chosen before that one, in case it does not help.
    var former: EditJudge.Agent?

    /// Whom the questions go to.
    var agent: EditJudge.Agent {
        get { .init(mind: mind, model: mind == .own ? nil : model, effort: effort ?? .standard) }
        set { (mind, model, effort) = (newValue.mind, newValue.model, newValue.effort == .standard ? nil : newValue.effort) }
    }

    /// Who decided in the last edit of this kind. Each kind has its own answer: an Edit Vlog has to ask somebody, and until this
    /// was kept apart, whoever keeps their tech videos on this Mac found Claude chosen the next time.
    static func last(_ style: EditStyle, in defaults: UserDefaults = .standard) -> EditJudge.Agent? {
        func kept(_ name: String) -> String? { defaults.string(forKey: "edit.\(style.rawValue).\(name)") }
        guard let mind = kept("mind").flatMap(EditJudge.Mind.init) else { return nil }
        // Whoever names somebody else for one run on the command line leaves the other one's model behind.
        let model = kept("model").flatMap { id in EditJudge.models(mind == .claude ? .codex : .claude).contains { $0.id == id } ? nil : id }
        return .init(mind: mind, model: mind == .own ? nil : model, effort: kept("effort").flatMap(EditJudge.Effort.init) ?? .standard)
    }

    /// The choices of the last edit of this kind. The levels and the note start afresh every time: the levels because the
    /// author wants to see -5.5 and -4 at the start of every job, the note because it is about one video. `picks` are those of this very
    /// video, if there are any: with them the job goes on, and its levels with it.
    static func remembered(_ style: EditStyle, minds: [EditJudge.Mind], picks: EditReviews.Last? = nil, standings: [EditJudge.Mind: EditJudge.Standing] = EditJudge.standings, in defaults: UserDefaults = .standard) -> EditOptions {
        var options = EditOptions()
        if let picks, picks.isOwn, let levels = picks.levels { options.levels = levels }
        func flag(_ name: String, _ standard: Bool) -> Bool { defaults.object(forKey: "edit.\(style.rawValue).\(name)") as? Bool ?? standard }
        // Whoever steps in for somebody does it as they usually do: a long think was wished from the other one.
        options.agent = last(style, in: defaults).flatMap { minds.contains($0.mind) ? $0 : nil } ?? .init(mind: minds.first ?? .own)
        // The tool may be too old for the model. Then it takes its own, and the window says why.
        if let model = options.model, !EditJudge.has(model, options.mind, standings) { options.model = nil }
        options.opening = flag("opening", true)
        options.balance = flag("balance", true)
        // Out with friends, what stays is a matter of taste far more than at the desk, so everything stays within reach.
        options.leaveCuts = flag("leaveCuts", style == .vlog)
        options.captions = style == .vlog && flag("captions", true)
        options.review = flag("review", true)
        return options
    }

    /// The choices as they were left when the window went away for an errand. When that did not help, it is whoever was chosen before, or the
    /// same tool with its own model, and `offered` steps in otherwise.
    func back(_ offered: EditJudge.Agent, minds: [EditJudge.Mind], standings: [EditJudge.Mind: EditJudge.Standing] = EditJudge.standings) -> EditOptions {
        var options = self
        (options.errand, options.former) = (nil, nil)
        func can(_ agent: EditJudge.Agent) -> Bool { minds.contains(agent.mind) && agent.model.map { EditJudge.has($0, agent.mind, standings) } != false }
        // A tool that seemed fine before seems fine after it too. Then it counts that it lacks the very thing it went for, and the other one
        // goes on. Where the tool's own model was chosen before, that one only stood in for this one.
        let isNoUse = errand != nil && former?.mind != mind && standings[mind]?.lacked == errand
        guard !can(agent) || isNoUse else { return options }
        // Whoever has just had it sign in wants that tool, also when it is too old for the model, and not somebody who stood in for it.
        let isIn = errand == .signIn && minds.contains(mind) && !isNoUse
        if let former, can(former), former.mind == mind || !isIn { options.agent = former } else if !minds.contains(mind) { options.agent = offered } else if !can(agent) { options.model = nil }
        return options
    }

    /// Whether whoever is offered only stands in for somebody who cannot be asked today: the one who decided the last time or, the first
    /// time, one who would have come before.
    static func isStandIn(_ offered: EditJudge.Agent, _ style: EditStyle, standings: [EditJudge.Mind: EditJudge.Standing], in defaults: UserDefaults = .standard) -> Bool {
        if let last = last(style, in: defaults) { return !last.isSame(as: offered) }
        return [EditJudge.Mind.claude, .codex].prefix { $0 != offered.mind }.contains { standings[$0]?.trouble != nil }
    }

    /// Whether somebody has chosen who decides, so that it stays that way. Nobody is asked about picks that are there already. One who
    /// only stands in goes on doing so with another effort. And whoever the window went away for, to sign in, was chosen with that.
    func isChosen(over offered: EditJudge.Agent, before: EditOptions?, _ style: EditStyle, standings: [EditJudge.Mind: EditJudge.Standing] = EditJudge.standings, in defaults: UserDefaults = .standard) -> Bool {
        // When the sign-in was no use, nobody was chosen by it.
        let isWanted = before.map { $0.agent.isSame(as: agent) && standings[mind]?.lacked != $0.errand } == true
        return opens == nil && (!agent.isSame(as: offered) || isWanted || !Self.isStandIn(offered, style, standings: standings, in: defaults))
    }

    /// `mind` is false when nobody has chosen who decides. A single evening on which Claude Code was signed out made “This Mac only” the
    /// choice of every evening after it.
    func remember(_ style: EditStyle, mind isChosen: Bool = true, in defaults: UserDefaults = .standard) {
        if isChosen {
            defaults.set(mind.rawValue, forKey: "edit.\(style.rawValue).mind")
            // The rules on this Mac have neither, and whoever goes back to the others after them finds what they had there.
            if mind != .own { for (name, value) in [("model", model), ("effort", effort?.rawValue)] { defaults.set(value, forKey: "edit.\(style.rawValue).\(name)") } }
        }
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
        /// The window was there already, and went away for a sign-in or an update: how it was left, and why that did not help.
        var before: EditOptions?
        var remark: String?
        /// Final Cut's process. It gets the keyboard back also when a browser had it last.
        var editor: pid_t?
    }

    /// Asks. Nil when the editor cancels.
    static func ask(_ style: EditStyle, _ subject: Subject, minds: [EditJudge.Mind]) -> EditOptions? {
        let previous = subject.before == nil ? NSWorkspace.shared.frontmostApplication : subject.editor.flatMap(NSRunningApplication.init)
        NSApp.setActivationPolicy(.accessory)
        defer {
            NSApp.setActivationPolicy(.prohibited)
            _ = previous?.activate(options: [])
        }
        var options = EditOptions.remembered(style, minds: minds, picks: subject.picks.first), message: String?
        let offered = options.agent
        if let before = subject.before { options = before.back(offered, minds: minds) }
        while true {
            let screen = Screen(style, subject, options, minds: minds, offered: offered, message: message)
            NSApp.activate(ignoringOtherApps: true)
            // A browser is in front when it comes back, and macOS does not have to let a program that waited behind it take over.
            if subject.before != nil || subject.remark != nil { AIEdit.later { screen.alert.window.orderFrontRegardless() } }
            let answer = screen.alert.answer(), isAgain = answer == screen.again
            guard answer != Screen.leaves else { return screen.read(options).0 }
            guard isAgain || answer == screen.edit else { return nil }
            (options, message) = screen.read(options, opens: isAgain)
            guard message == nil else { continue }
            options.remember(style, mind: options.isChosen(over: offered, before: subject.before, style))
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

    /// What a longer think costs.
    static func explain(_ effort: EditJudge.Effort, isMetered: Bool = false) -> String? {
        if effort == .ultra { return "Ultra effort may take longer and \(isMetered ? "cost more" : "use more of your plan")." }
        return effort.extra == 0 ? nil : "\(effort.title) effort takes about \(MixReport.count(Int((effort.extra / 60).rounded()), "minute")) longer and \(isMetered ? "costs several times as much" : "uses more of your plan")."
    }

    /// How a choice is named in the window. Where there are several models, the one the tool takes by itself is called that.
    static func named(_ mind: EditJudge.Mind, _ model: EditJudge.Model?, of models: [EditJudge.Model]) -> String {
        guard let model else { return models.isEmpty ? mind.title : "\(mind.service) (default model)" }
        return mind == .claude ? "\(mind.title) \(model.name)" : model.name
    }

    /// A line about a tool, and the button beside it.
    struct Advice: Equatable {
        var text: String
        var errand: EditJudge.Errand?
        /// Whom the editor wants to ask, once that is done.
        var agent = EditJudge.Agent(mind: .own)
    }

    /// What to do about a tool that is on this Mac and cannot be asked. Said when it is one of those that are `wanted`, or when there is
    /// no other to ask. Where there is none at all, one sentence says what they are called: it stands under the one about
    /// Claude and ChatGPT, and nothing else in the window tells how to get them. A tool can also be too old for the model that decided
    /// the last time, or take itself to be signed in when it is not.
    ///
    /// Wanted are the one that decided the last time and, before it, the one the window went away for.
    static func advice(minds: [EditJudge.Mind], wanted: [EditJudge.Agent], standings: [EditJudge.Mind: EditJudge.Standing]) -> [Advice] {
        let isAlone = !minds.contains { $0 != .own }
        var told = [Advice]()
        for mind in [EditJudge.Mind.claude, .codex] {
            let its = wanted.first { $0.mind == mind }, agent = its ?? .init(mind: mind)
            if !minds.contains(mind) {
                guard isAlone || its != nil, let trouble = standings[mind]?.trouble else { continue }
                told.append(.init(text: trouble.localizedDescription, errand: EditJudge.errand(for: agent, standings), agent: agent))
            } else if let errand = standings[mind]?.lacked {
                // Whoever has gone on with the other one, which can be asked, is not told so in every window from then on.
                guard its != nil || !wanted.contains(where: { $0.mind != .own && minds.contains($0.mind) }) else { continue }
                told.append(.init(text: "\(mind.program) was \(errand == .signIn ? "not signed in" : "too old") the last time.", errand: errand, agent: agent))
            } else if let model = agent.model, !EditJudge.has(model, mind, standings) {
                told.append(.init(text: "\(mind.program) is too old for \(agent.title).", errand: EditJudge.errand(for: agent, standings), agent: agent))
            }
        }
        return told.isEmpty && isAlone ? [.init(text: "To have one of them decide, install Claude Code or Codex and sign in.")] : told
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
        /// Who was to decide when the window came up first.
        private let subject: Subject, began: EditJudge.Agent
        /// Who decides, with which model, and how long that one may think.
        let popup = NSPopUpButton(), efforts = NSPopUpButton()
        private var effort = [NSView]()
        let speech: NSTextField, limit: NSTextField, note = NSTextField(string: "")
        let opening: NSButton, balance: NSButton, leave: NSButton, captions: NSButton, review: NSButton
        /// What the alert says when the editor wants a new cut, and when the last picks are to be opened again.
        let edit: NSApplication.ModalResponse, again: NSApplication.ModalResponse?
        /// And when it closes for a sign-in or an update.
        static let leaves = NSApplication.ModalResponse(7001)
        /// What there is a button for.
        private(set) var helps = [NSButton]()
        private var advice = [Advice]()
        /// The one that was pressed, and the last one chosen that can be asked.
        private var pressed: Advice?, former: EditJudge.Agent?
        /// The effort that is wished for, and whether it was set by hand. A model that cannot think for so long shows another one, and the
        /// next one that can has the wish again.
        private var wish = EditJudge.Effort.standard, hasEffort = false
        private let minds: [EditJudge.Mind], models: [EditJudge.Mind: [EditJudge.Model]]
        private let standings: [EditJudge.Mind: EditJudge.Standing]
        private let explanation = NSTextField(wrappingLabelWithString: "")
        /// What stands in the empty note field.
        private let example: String
        private static let width: CGFloat = 450

        /// `offered` is who was to decide when the window came up first. It comes up again when a level is wrong.
        init(_ style: EditStyle, _ subject: Subject, _ options: EditOptions, minds: [EditJudge.Mind], offered: EditJudge.Agent? = nil, last: EditJudge.Agent? = nil, standings: [EditJudge.Mind: EditJudge.Standing] = EditJudge.standings,
             models: (EditJudge.Mind) -> [EditJudge.Model] = EditJudge.models, message: String?) {
            (self.minds, self.standings, self.subject, began) = (minds, standings, subject, offered ?? options.agent)
            // The window can be up again, because a level was wrong. An effort that was set by hand before that still is one.
            hasEffort = options.agent.isSame(as: began) && options.agent.effort != began.effort
            var choices = Dictionary(uniqueKeysWithValues: minds.map { ($0, models($0)) })
            // A saved model may have moved down the list since the last edit. Its version and effort limits still apply.
            if options.mind == .codex, let id = options.model, choices[.codex]?.contains(where: { $0.id == id }) == false,
               let saved = EditJudge.reported(id, .codex) { choices[.codex]?.append(saved) }
            self.models = choices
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
            alert.informativeText = [message ?? subject.remark, kept.map(EditDialog.describe), EditDialog.describe(style, subject)].compactMap { $0 }.joined(separator: "\n\n")
            if isFirst { alert.addButton(withTitle: "Open Last Picks") }
            alert.addButton(withTitle: EditDialog.new(beside: kept)).isEnabled = !minds.isEmpty && subject.missing == nil
            if kept != nil, !isFirst { alert.addButton(withTitle: "Open Those Picks") }
            alert.addButton(withTitle: "Cancel")

            popup.autoenablesItems = false
            func offer(_ title: String, _ agent: EditJudge.Agent?) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                (item.representedObject, item.isEnabled) = (agent, agent != nil)
                popup.menu?.addItem(item)
                if let agent, minds.contains(agent.mind), agent.mind == options.mind, agent.model == options.model { popup.select(item) }
            }
            // The first one is chosen at the beginning, and choosing somebody who has to sign in closes the window.
            if minds.isEmpty, subject.missing == nil { offer("Nobody yet", nil) }
            /// The tools apart, where one of them has several entries.
            func part() { if popup.numberOfItems > 0, self.models.values.contains(where: { !$0.isEmpty }) { popup.menu?.addItem(.separator()) } }
            for mind in minds {
                let models = self.models[mind] ?? []
                part()
                offer(EditDialog.named(mind, nil, of: models), .init(mind: mind))
                // One the tool is too old for is shown all the same, with what to do. Only Claude Code can be updated from here.
                for model in models {
                    let name = EditDialog.named(mind, model, of: models), isKnown = model.isKnown(to: standings[mind]?.version)
                    offer(isKnown ? name : mind == .claude ? "\(name), update first…" : "\(name), needs a newer \(mind.program)", isKnown || mind == .claude ? .init(mind: mind, model: model.id) : nil)
                }
                // One that was set by hand.
                if mind == options.mind, let own = options.model, !models.contains(where: { $0.id == own }) { offer(EditJudge.title(of: own, mind), .init(mind: mind, model: own)) }
            }
            // One that is on this Mac and cannot be asked is shown with the reason, or it would seem not to have been found. If it can help
            // itself, that is offered. What it is wanted for is what the window went away for, or what was chosen the last time: a sign-in to
            // one of the two does not change what the other is for.
            let wanted = [subject.before?.agent, last ?? EditOptions.last(style)].compactMap { $0 }
            // One that is being brought up to date at this moment may not be there, or not start, and that says nothing about it.
            let away = EditJudge.updating
            for mind in [EditJudge.Mind.claude, .codex] where !minds.contains(mind) && subject.missing == nil {
                guard let trouble = standings[mind]?.trouble else { continue }
                let agent = wanted.first { $0.mind == mind } ?? .init(mind: mind)
                part()
                // It has to be the tool's own trouble that can be helped, and not only that the model is too new for it.
                if let errand = EditJudge.errand(for: .init(mind: mind), standings) { offer(errand.title(mind), agent) } else { offer("\(mind.title), \(mind == away ? "being updated" : EditDialog.short(trouble))", nil) }
            }
            efforts.autoenablesItems = false
            efforts.addItems(withTitles: EditJudge.Effort.common.map(\.title))
            wish = options.agent.effort
            for menu in [popup, efforts] {
                menu.target = self
                menu.action = #selector(changed)
            }
            popup.setAccessibilityLabel("What stays is decided by")
            efforts.setAccessibilityLabel("Effort")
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
            // One line that reads as a sentence. The menu is as wide as its longest line, and its button is not.
            effort = [label("at"), efforts, label("effort")]
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            popup.widthAnchor.constraint(lessThanOrEqualToConstant: 205).isActive = true
            // Without the footage nothing is decided.
            let isOpen = subject.missing == nil
            var rows: [NSView] = isOpen ? [row([label("Decided by"), popup] + effort), explanation] : []
            advice = isOpen ? EditDialog.advice(minds: minds, wanted: wanted, standings: standings).filter { $0.errand != nil || away == nil || ![away, .own].contains($0.agent.mind) } : []
            for (index, advice) in advice.enumerated() {
                let line = NSTextField(wrappingLabelWithString: advice.text)
                small(line)
                guard let errand = advice.errand else { rows.append(line); continue }
                let button = NSButton(title: errand.title(advice.agent.mind), target: self, action: #selector(help))
                (button.controlSize, button.font, button.tag) = (.small, .systemFont(ofSize: NSFont.systemFontSize(for: .small)), index)
                helps.append(button)
                rows.append(row([line, button]))
            }
            if subject.picks.count > 1 {
                for last in subject.picks { picks.addItem(withTitle: EditDialog.named(last, isCut: last.found == .footage && kept?.found == .made)) }
                picks.selectItem(at: options.opens.flatMap { id in subject.picks.firstIndex { $0.id == id } } ?? 0)
                picks.setAccessibilityLabel("Picks to open")
                // The longest entry would take the room of the words before it.
                picks.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
            if isOpen { stack.setCustomSpacing(3, after: rows[decides]) }
            if head > 0 { stack.setCustomSpacing(14, after: rows[head - 1]) }
            stack.setCustomSpacing(14, after: rows[rows.count - 3])
            stack.setCustomSpacing(4, after: rows[rows.count - 2])
            stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
            // The longest explanation sets the height, so that nothing jumps when another one is chosen.
            let heights = minds.flatMap { mind in EditJudge.Effort.allCases.map { effort in explanation.stringValue = explained(.init(mind: mind, effort: effort)); return explanation.fittingSize.height } }
            explanation.heightAnchor.constraint(greaterThanOrEqualToConstant: heights.max() ?? 0).isActive = true
            changed()
            stack.setFrameSize(stack.fittingSize)
            alert.accessoryView = stack
            // Only the levels can be wrong, or a note for which there is no new cut.
            alert.window.initialFirstResponder = note.isEnabled && (message == nil || message == EditDialog.unread(beside: kept)) ? note : speech
        }

        /// Whoever has typed a wish, or chosen somebody else to decide, wants a new cut: Return is for that one then. Having somebody sign in
        /// is such a choice.
        private func aim() {
            guard let again, alert.buttons.count == 3 else { return }
            var offered = began
            offered.effort = nearest(began.effort, began)
            let isNew = !minds.isEmpty && ((note.isEnabled && !typed.isEmpty) || agent != offered || subject.before?.mind == mind), first = again == .alertFirstButtonReturn && !isNew ? 0 : again == .alertFirstButtonReturn ? 1 : 0
            for (index, button) in alert.buttons.prefix(2).enumerated() { button.keyEquivalent = index == first ? "\r" : "" }
        }

        func controlTextDidChange(_ notification: Notification) { aim() }

        private var typed: String { note.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

        private func explained(_ agent: EditJudge.Agent) -> String {
            // An Edit Vlog with nobody to ask yet.
            guard !minds.isEmpty || subject.missing != nil else { return "Edit Vlog goes by what was said, and Claude or ChatGPT has to judge that. Sound and picture stay on this Mac." }
            let isMetered = standings[agent.mind]?.isMetered == true, longer = agent.mind == .own ? nil : EditDialog.explain(agent.effort, isMetered: isMetered)
            return [EditDialog.explain(agent.mind, isMetered: isMetered), longer].compactMap { $0 }.joined(separator: " ")
        }

        /// Only offer Ultra for an explicit Codex model that lists it. For other efforts the default follows the first model.
        private func can(_ agent: EditJudge.Agent) -> [EditJudge.Effort] {
            guard agent.mind == .codex, let list = models[.codex] else { return EditJudge.Effort.common }
            if let id = agent.model { return list.first { $0.id == id }?.efforts ?? EditJudge.Effort.common }
            return list.first?.efforts.filter { $0 != .ultra } ?? EditJudge.Effort.common
        }

        /// The most of a wished effort that a model can do.
        private func nearest(_ wish: EditJudge.Effort, _ agent: EditJudge.Agent) -> EditJudge.Effort {
            let can = can(agent), upTo = EditJudge.Effort.allCases.prefix { $0 != wish } + [wish]
            return can.last(where: upTo.contains) ?? can.first ?? .standard
        }

        @objc private func changed(_ sender: Any? = nil) {
            if sender as? NSPopUpButton === efforts { (wish, hasEffort) = (EditJudge.Effort.allCases.first { $0.title == efforts.titleOfSelectedItem } ?? .standard, true) }
            guard errand == nil else { makeRoom(); return }
            former = agent
            let allowed = can(agent), choices = allowed.contains(.ultra) ? EditJudge.Effort.allCases : EditJudge.Effort.common
            let titles = choices.map(\.title)
            if efforts.itemTitles != titles { efforts.removeAllItems(); efforts.addItems(withTitles: titles) }
            for (item, effort) in zip(efforts.itemArray, choices) { item.isEnabled = allowed.contains(effort) }
            efforts.selectItem(withTitle: agent.effort.title)
            for view in effort { view.isHidden = mind == .own }
            efforts.isEnabled = subject.missing == nil
            explanation.stringValue = explained(agent)
            popup.setAccessibilityHelp(explanation.stringValue)
            for field in [speech, limit] { field.isEnabled = balance.state == .on }
            // The rules on this Mac do not know what is said, so they can neither pick a moment nor follow a wish. What was set
            // or typed stays, in case somebody else is chosen after all.
            for control in [opening, note] as [NSControl] { control.isEnabled = mind != .own && subject.missing == nil }
            popup.isEnabled = subject.missing == nil
            note.placeholderString = mind == .own ? "Only Claude or ChatGPT can follow a note" : example
            aim()
        }

        @objc private func help(_ sender: NSButton) {
            var wanted = advice[sender.tag]
            // What stands there now is what the tool is wanted for. Unless its own model only stands in for the one it is too old for. And a line
            // about a model names that one, and it stays.
            if mind == wanted.agent.mind, standings[mind]?.lacked != nil, agent.model != nil || wanted.agent.model.map({ EditJudge.has($0, mind, standings) }) != false { wanted.agent = agent }
            pressed = wanted
            makeRoom()
        }

        /// A sign-in takes its time and happens in the browser, so the window makes room and comes back later. In a check nobody has shown it.
        private func makeRoom() { if NSApp.modalWindow != nil { NSApp.stopModal(withCode: Self.leaves) } }

        private var mind: EditJudge.Mind { agent.mind }
        /// What has to be done first for the one that is chosen.
        private var errand: EditJudge.Errand? { pressed?.errand ?? EditJudge.errand(for: agent, standings) }
        /// As it is chosen. The rules on this Mac do not think, so there is no effort of theirs to tell apart.
        private var agent: EditJudge.Agent {
            guard var agent = pressed?.agent ?? popup.selectedItem?.representedObject as? EditJudge.Agent, agent.mind != .own else { return .init(mind: .own, effort: began.mind == .own ? began.effort : .standard) }
            // Somebody who has to sign in first comes with the effort of the last time, which the menu of a stand-in does not show. What is set
            // there by hand counts for more.
            if hasEffort || agent.effort == .standard { agent.effort = nearest(wish, agent) }
            else if agent.effort == .ultra { agent.effort = nearest(.ultra, agent) }
            return agent
        }

        /// The choices as they stand, and what is wrong with them in words. `opens` when the picks that are there are to be opened again.
        func read(_ before: EditOptions, opens: Bool = false) -> (EditOptions, String?) {
            var options = before
            (options.agent, options.errand, options.former) = (agent, errand, errand == nil ? nil : former)
            options.opening = opening.state == .on
            options.balance = balance.state == .on
            options.leaveCuts = leave.state == .on
            options.captions = captions.state == .on
            options.review = review.state == .on
            options.note = typed
            // When the window goes away for an errand, it comes back with the same ones chosen.
            options.opens = opens || errand != nil ? subject.picks.indices.contains(picks.indexOfSelectedItem) ? subject.picks[picks.indexOfSelectedItem].id : subject.picks.first?.id : nil
            let (levels, problem) = LevelsDialog.read(speech: speech.stringValue, limit: limit.stringValue, before: before.levels)
            options.levels = levels
            // Nobody would read it.
            if opens, note.isEnabled, !typed.isEmpty { return (options, EditDialog.unread(beside: subject.picks.first)) }
            return (options, options.balance ? problem : nil)
        }
    }

    /// Saves a picture of the window without showing it. For checking how it looks on a Mac with no display to look at.
    static func picture(_ style: EditStyle, to url: URL, subject: Subject? = nil, options: EditOptions? = nil, minds: [EditJudge.Mind] = [.claude, .codex, .own], last: EditJudge.Agent? = nil,
                        standings: [EditJudge.Mind: EditJudge.Standing] = [:], models: (EditJudge.Mind) -> [EditJudge.Model] = EditJudge.models, message: String? = nil) -> Bool {
        let subject = subject ?? Subject(name: "Phones – \(style.title)", clips: 64, seconds: 4325, isWhole: true, left: [("title", 3), ("connected clip", 2)], takes: 720)
        let alert = Screen(style, subject, options ?? .remembered(style, minds: minds), minds: minds, last: last, standings: standings, models: models, message: message).alert
        // Light, so that the text shows on the picture's white ground.
        alert.window.appearance = NSAppearance(named: .aqua)
        alert.layout()
        guard let view = alert.window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
