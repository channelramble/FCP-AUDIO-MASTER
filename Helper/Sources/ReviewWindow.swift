import AppKit
import AVFoundation

/// The window in which a cut is looked over before it becomes a project: the video as a script, with a picture beside it that plays what
/// the project will be, and the takes of the line that is at hand.
///
/// Nothing in it has to be touched. Whoever is happy with the picks presses Make Project. Every change is kept at once, so the window can
/// be closed at any time and opened again another day.
@MainActor
final class ReviewWindow: NSObject {
    /// How the editor left it. `unsaved` when it was closed though the last changes could not be put down.
    enum End { case make, later, unsaved }

    private(set) var review: EditReview
    private(set) var list = ReviewList()
    private(set) var items = [ReviewList.Item]()
    /// The row that is at hand. What the picture shows and what the keys change goes by it.
    private(set) var current: ReviewList.Item?
    /// The video as it is now.
    private(set) var run: EditReview.Run
    /// The places that need no other look.
    private(set) var looked: Set<Int>
    let window: NSWindow
    /// Told how the window was left. It is closed by then.
    var ended: (End) -> Void = { _ in }

    /// What the new project needs and is not there. The checks put a stand-in in here.
    var missing: @Sendable (AIEdit.Job, [EditPiece]) async -> AIEdit.Missing? = { await AIEdit.missing($0, for: $1) }

    private let cut: EditReviews.Cut
    private let keep: @Sendable (EditReview, Set<Int>) throws -> Void
    /// The lines of each gap that is listed, by the first of them.
    private var gaps = [Int: [Int]]()
    /// What of the files is open, by the recording it belongs to, and whether that is all there will be.
    private var sources = [Int: ReviewFilm.Source](), opening = 0
    private(set) var isOpen = false
    private let sounds: [Int: EditSound]
    /// The phrases with a word that gets a bleep in the project, and those that have one in the teaser. More words do there: everybody hears it.
    private let bleeped: (line: Set<Int>, teaser: Set<Int>)
    /// The film in the picture, which can hold a line that is not in the video, to hear how it would be.
    private var shown: (pieces: [EditPiece], run: EditReview.Run)?
    private var filming = 0
    /// How that film is to begin, for as long as it is still being put together. The one before it goes on in the picture until then.
    private var coming: (seconds: Double, rate: Float, stop: Double?)?
    /// The film is the video as it was before the last changes. They were about lines that had been heard already, and it may play on.
    private var isBehind = false
    /// The row at hand goes along with the sound. Not while a single line or place is listened to, and the list stays where somebody has
    /// scrolled to meanwhile.
    private var follows = false, isAway = false
    /// What is being heard, a line or the teaser, since when, and what was heard before it: a key comes a little after what it is meant for.
    private var hearing: (item: ReviewList.Item?, since: TimeInterval) = (nil, 0), heardBefore: ReviewList.Item?
    /// The teaser that was taken out. V brings it back.
    private var teaserBefore = [Int]()
    /// The places that were played. Only of those Tab says that they are done.
    private var played = Set<Int>()
    /// What is being played by itself, when that is not just the row at hand: a place, or the teaser that somebody has just chosen.
    private enum Part: Equatable { case place(Int), teaser }
    private var part: Part?
    /// What was to be played while its footage was still being opened. It plays when that is there, if the same row is at hand then.
    private var wish: (item: ReviewList.Item?, play: () -> Void)?
    /// A picture is made of the last of several quick changes. And only a long wait for one is worth a word.
    private var due: Timer?, patience: Timer?
    /// What stands in place of the picture for as long as the footage is not there.
    private var absent: String?
    private var heights = [ReviewRowLook: CGFloat](), measured: CGFloat = 0
    private var isSelecting = false
    /// Several rows are selected because they are one place, and not by hand.
    private var isPlaces = false
    /// Saving goes on beside the window, one change after the other.
    private let saver = DispatchQueue(label: "review.save", qos: .userInitiated)
    private var toldTimer: Timer?
    /// It is being left, it has been left, and it was said that the last changes could not be saved.
    private var isLeaving = false, isOver = false, isWarned = false

    // The views.
    let screen = ReviewScreen()
    private let table = ReviewTable(), scroll = NSScrollView()
    private let length = ReviewLook.label("", .monospacedDigitSystemFont(ofSize: 30, weight: .semibold), .labelColor), since = ReviewLook.label("", .systemFont(ofSize: 12))
    private let views = NSSegmentedControl(), search = NSSearchField()
    private let disabledClips = NSButton(checkboxWithTitle: "Keep disabled clips", target: nil, action: nil)
    var includesDisabledClips: Bool { disabledClips.state == .on }
    private let veil = ReviewLook.label("", .systemFont(ofSize: 13)), clock = ReviewLook.label("", ReviewLook.digits)
    private var playButton = NSButton(), speedButton = NSButton()
    private let details = ReviewStack(), detailScroll = NSScrollView()
    /// Which row they are about, and where its takes begin.
    private var detailed: ReviewList.Item?, takesHead: NSView?
    private let told = NSTextField(wrappingLabelWithString: "")
    private var showMe = NSButton(), later = NSButton(), make = NSButton(), tells = NSLayoutConstraint()
    private let pauses = NSPopUpButton(), pausesName = ReviewLook.label("Pauses:", .systemFont(ofSize: 12))
    private var speed: Float = 1

    /// `keep` puts the changes down. It is called away from the main thread.
    init(_ cut: EditReviews.Cut, looked: Set<Int> = [], size: NSSize = NSSize(width: 1180, height: 760), keep: @escaping @Sendable (EditReview, Set<Int>) throws -> Void) {
        (self.cut, self.keep, review, run, self.looked) = (cut, keep, cut.review, cut.review.run(), looked)
        var sounds = [Int: EditSound]()
        for (index, recording) in cut.thought.shoot.recordings.enumerated() where !recording.isMute { sounds[index] = cut.thought.heard[recording.asset.identifier]?.sound }
        self.sounds = sounds
        func bleeped(_ inOpening: Bool) -> Set<Int> { Set(cut.review.phrases.filter { !EditBleep.words(in: $0.text, inOpening: inOpening).isEmpty }.map(\.id)) }
        self.bleeped = (bleeped(false), bleeped(true))
        window = ReviewPane(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()
        window.title = cut.job.name
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 900, height: 560)
        // Beside a picture everything else is dark, as in Final Cut.
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        build()
        window.setContentSize(size)
        window.contentView?.layoutSubtreeIfNeeded()
        refresh()
        select(items.first { if case .line = $0 { return true } else { return false } } ?? items.first)
    }

    // MARK: Building

    private func build() {
        let content = ReviewGround()
        window.contentView = content
        func add(_ view: NSView, _ constraints: [NSLayoutConstraint]) { view.translatesAutoresizingMaskIntoConstraints = false; if view.superview == nil { content.addSubview(view) }; NSLayoutConstraint.activate(constraints) }

        disabledClips.controlSize = .small
        disabledClips.font = .systemFont(ofSize: 12)
        disabledClips.state = cut.job.options.leaveCuts ? .on : .off
        disabledClips.target = self
        disabledClips.action = #selector(outputChanged)
        disabledClips.toolTip = "Off makes a continuous cut. On leaves rejected clips in the timeline, where they take up time. Press V in Final Cut to restore a clip. Your saved picks stay available either way."
        length.toolTip = "Length of the picks you can play here, excluding disabled clips."
        views.segmentCount = ReviewList.View.allCases.count
        views.trackingMode = .selectOne
        views.target = self
        views.action = #selector(viewChosen)
        views.refusesFirstResponder = true
        views.selectedSegment = 0
        search.placeholderString = "Find words in any take"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searched)
        // ⌘Z after a search is for the cut, not for the letters typed.
        search.cell?.setAccessibilityLabel("Find words in any take")
        (search.cell as? NSTextFieldCell)?.allowsUndo = false

        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.allowsTypeSelect = false
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAutomaticRowHeights = false
        table.dataSource = self
        table.delegate = self
        table.pressed = { [weak self] in self?.pressed($0) ?? false }
        table.rowClicked = { [weak self] in self?.clicked($0, $1) }
        table.setAccessibilityLabel("Lines of the video")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSScrollView.didLiveScrollNotification, object: scroll)

        screen.heard = { [weak self] in self?.heard($0) }
        screen.ended = { [weak self] in self?.stopped() }
        screen.waits = { [weak self] in self?.waits($0) }
        screen.failed = { [weak self] in self?.cover("This cannot be played: \($0)") }
        screen.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(playOrPause)))
        veil.alignment = .center
        veil.maximumNumberOfLines = 3
        veil.lineBreakMode = .byWordWrapping

        func round(_ symbol: String, _ size: CGFloat, _ name: String, _ action: Selector) -> NSButton {
            let button = ReviewLook.button("", self, action)
            button.image = ReviewLook.symbol(symbol, size)
            button.isBordered = false
            button.toolTip = name
            button.setAccessibilityLabel(name)
            return button
        }
        let back = round("backward.end.fill", 14, "The line before (↑)", #selector(lineBefore)), next = round("forward.end.fill", 14, "The next line (↓)", #selector(lineAfter))
        playButton = round("play.fill", 20, "Play (Space)", #selector(playOrPause))
        speedButton = ReviewLook.button("1×", self, #selector(changeSpeed))
        speedButton.bezelStyle = .accessoryBarAction
        speedButton.toolTip = "How fast it plays (L faster, J backwards, K stop)"
        let transport = NSStackView(views: [back, playButton, next, clock])
        transport.spacing = 14
        transport.setCustomSpacing(18, after: next)

        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 6
        details.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 12, right: 0)
        detailScroll.documentView = details
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        detailScroll.automaticallyAdjustsContentInsets = false
        details.translatesAutoresizingMaskIntoConstraints = false

        showMe = ReviewLook.button("Show Me", self, #selector(nextPlace))
        later = ReviewLook.button("Later", self, #selector(leaveForLater))
        make = ReviewLook.button("Make Project", self, #selector(makeProject))
        make.keyEquivalent = "\r"
        make.keyEquivalentModifierMask = .command
        make.bezelColor = .controlAccentColor
        make.toolTip = "Makes the project in Final Cut Pro (⌘↩)"
        if cut.job.options.captions && cut.job.options.mind != .own && cut.job.hasTitle {
            make.toolTip = "Make Project (⌘↩) reuses matching caption reviews. New lines go to \(cut.job.options.agent.title) with the transcript and may use quota."
        }
        later.toolTip = "Closes the window. Your picks are kept."
        showMe.toolTip = "Goes to the next place that is worth a look (Tab)"
        for button in [showMe, later, make] { button.controlSize = .large }
        // The pace of the whole video: at the desk half a minute of twenty, between friends two or three.
        for (title, value) in [("Shorter", EditReview.Pauses.short), ("As Usual", .usual), ("Longer", .long)] { pauses.addItem(withTitle: title); pauses.lastItem?.representedObject = value.rawValue }
        pauses.target = self
        pauses.action = #selector(pausesChosen)
        pauses.refusesFirstResponder = true
        pauses.setAccessibilityLabel("Pauses")
        pauses.toolTip = "How long a pause may be that is left as it is"
        let hints = ReviewLook.label("Space play   V in or out   ← → take   ⇥ next place   T teaser", ReviewLook.small)
        told.font = .systemFont(ofSize: 12)
        told.isSelectable = false
        told.maximumNumberOfLines = 3
        told.cell?.truncatesLastVisibleLine = true
        told.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let line = NSBox(), foot = NSBox()
        for box in [line, foot] { box.boxType = .separator }
        for view in [length, since, disabledClips, views, search, line, scroll, screen, veil, transport, speedButton, detailScroll, foot, told, showMe, hints, pausesName, pauses, later, make] as [NSView] { content.addSubview(view) }
        let side = NSLayoutGuide()
        content.addLayoutGuide(side)
        // Not as strong as the wish of a window to be as large as it was made.
        let wide = side.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 0.38)
        wide.priority = .init(490)
        add(length, [length.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18), length.topAnchor.constraint(equalTo: content.topAnchor, constant: 10)])
        add(since, [since.leadingAnchor.constraint(equalTo: length.trailingAnchor, constant: 12), since.bottomAnchor.constraint(equalTo: length.centerYAnchor, constant: -1)])
        add(disabledClips, [disabledClips.leadingAnchor.constraint(equalTo: since.leadingAnchor), disabledClips.topAnchor.constraint(equalTo: length.centerYAnchor, constant: 1), disabledClips.trailingAnchor.constraint(lessThanOrEqualTo: views.leadingAnchor, constant: -10)])
        since.lineBreakMode = .byTruncatingTail
        since.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add(search, [search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16), search.centerYAnchor.constraint(equalTo: length.centerYAnchor), search.widthAnchor.constraint(equalToConstant: 190)])
        add(views, [views.trailingAnchor.constraint(equalTo: search.leadingAnchor, constant: -14), views.centerYAnchor.constraint(equalTo: length.centerYAnchor), since.trailingAnchor.constraint(lessThanOrEqualTo: views.leadingAnchor, constant: -12)])
        add(line, [line.leadingAnchor.constraint(equalTo: content.leadingAnchor), line.trailingAnchor.constraint(equalTo: content.trailingAnchor), line.topAnchor.constraint(equalTo: length.bottomAnchor, constant: 8)])
        NSLayoutConstraint.activate([side.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16), wide, side.widthAnchor.constraint(greaterThanOrEqualToConstant: 340), side.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
                                     // The picture leaves room for the takes, also in a window that is wide and flat.
                                     side.widthAnchor.constraint(lessThanOrEqualTo: content.heightAnchor, multiplier: 0.75)])
        add(scroll, [scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: side.leadingAnchor, constant: -12), scroll.topAnchor.constraint(equalTo: line.bottomAnchor), scroll.bottomAnchor.constraint(equalTo: foot.topAnchor)])
        add(screen, [screen.leadingAnchor.constraint(equalTo: side.leadingAnchor), screen.trailingAnchor.constraint(equalTo: side.trailingAnchor), screen.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 14), screen.heightAnchor.constraint(equalTo: screen.widthAnchor, multiplier: 9 / 16)])
        add(veil, [veil.centerXAnchor.constraint(equalTo: screen.centerXAnchor), veil.centerYAnchor.constraint(equalTo: screen.centerYAnchor), veil.widthAnchor.constraint(lessThanOrEqualTo: screen.widthAnchor, constant: -40)])
        add(transport, [transport.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 2), transport.topAnchor.constraint(equalTo: screen.bottomAnchor, constant: 9)])
        add(speedButton, [speedButton.trailingAnchor.constraint(equalTo: side.trailingAnchor), speedButton.centerYAnchor.constraint(equalTo: transport.centerYAnchor)])
        add(detailScroll, [detailScroll.leadingAnchor.constraint(equalTo: side.leadingAnchor), detailScroll.trailingAnchor.constraint(equalTo: side.trailingAnchor), detailScroll.topAnchor.constraint(equalTo: transport.bottomAnchor, constant: 10), detailScroll.bottomAnchor.constraint(equalTo: hints.topAnchor, constant: -6)])
        NSLayoutConstraint.activate([details.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor), details.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor), details.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor)])
        add(hints, [hints.leadingAnchor.constraint(equalTo: side.leadingAnchor), hints.trailingAnchor.constraint(lessThanOrEqualTo: side.trailingAnchor), hints.bottomAnchor.constraint(equalTo: foot.topAnchor, constant: -8)])
        add(foot, [foot.leadingAnchor.constraint(equalTo: content.leadingAnchor), foot.trailingAnchor.constraint(equalTo: content.trailingAnchor), foot.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -52)])
        // The button comes first and stays where it is: whoever clicks through the places finds it under the pointer again, whatever is said.
        add(showMe, [showMe.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16), showMe.centerYAnchor.constraint(equalTo: make.centerYAnchor)])
        tells = told.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18)
        add(told, [tells, told.trailingAnchor.constraint(lessThanOrEqualTo: pausesName.leadingAnchor, constant: -16), told.centerYAnchor.constraint(equalTo: make.centerYAnchor)])
        add(make, [make.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16), make.centerYAnchor.constraint(equalTo: content.bottomAnchor, constant: -26)])
        add(later, [later.trailingAnchor.constraint(equalTo: make.leadingAnchor, constant: -10), later.centerYAnchor.constraint(equalTo: make.centerYAnchor)])
        add(pauses, [pauses.trailingAnchor.constraint(equalTo: later.leadingAnchor, constant: -16), pauses.centerYAnchor.constraint(equalTo: make.centerYAnchor)])
        add(pausesName, [pausesName.trailingAnchor.constraint(equalTo: pauses.leadingAnchor, constant: -6), pausesName.centerYAnchor.constraint(equalTo: make.centerYAnchor)])
        for view in [length, views, search, showMe, pausesName, pauses, later, make] as [NSView] { view.setContentCompressionResistancePriority(.required, for: .horizontal) }
        window.initialFirstResponder = table
    }

    // MARK: Showing

    /// The preview always skips rejects. In Final Cut those same pieces consume timeline
    /// time if disabled. Use the project planner so this estimate follows trims and pauses.
    @objc private func outputChanged() {
        let now = run.seconds, before = cut.seconds
        // The difference between the two lengths as they are shown, or 17:45 and one second less would be "−0:00".
        let change = Int(now.rounded(.down)) - Int(before.rounded(.down)), footage = ReviewList.clock(cut.job.shoot.seconds)
        let summary = review.changes == 0 ? "as picked, from \(footage)" : "\(MixReport.count(review.changes, "change"))\(change == 0 ? "" : ", \(change < 0 ? "−" : "+")\(ReviewList.clock(Double(abs(change))))")"
        if includesDisabledClips {
            let frames = review.pieces(leaveCuts: true).reduce(0) { $0 + $1.frames }
            since.stringValue = "Timeline " + ReviewList.clock(Double(frames) / review.shoot.fps)
            since.toolTip = "Including disabled clips. The preview is \(ReviewList.clock(now)) (\(summary))."
        } else {
            since.stringValue = summary
            since.toolTip = "Continuous timeline matching the preview. " + summary
        }
        disabledClips.setAccessibilityHelp(disabledClips.toolTip)
    }

    /// Brings everything in line with the cut as it is now. The list keeps its place.
    private func refresh() {
        run = review.run()
        let now = run.seconds
        length.stringValue = ReviewList.clock(now)
        outputChanged()
        let left = review.places.indices.filter { !isDone($0) }.count, takes = ReviewList.count(.takes, review)
        for view in ReviewList.View.allCases {
            views.setLabel(["The Video", "Worth a Look \(left > 0 || review.places.isEmpty ? "\(left)" : "✓")", "Other Takes \(takes)", "Everything"][view.rawValue], forSegment: view.rawValue)
            views.setEnabled(has(view), forSegment: view.rawValue)
        }
        make.isEnabled = now > 0 && !isLeaving
        pauses.selectItem(at: [.short, .usual, .long].firstIndex(of: review.choices.pauses) ?? 1)
        reload()
        say()
    }

    /// Whether there is anything to see in a view.
    private func has(_ view: ReviewList.View) -> Bool { view == .video || view == .all || ReviewList.count(view, review) > 0 }

    /// Lists the rows again. Those at hand stay selected and where they were on the screen.
    private func reload() {
        let before = items, chosen = Set(table.selectedRowIndexes.compactMap { before.indices.contains($0) ? before[$0] : nil }), top = current.flatMap { before.firstIndex(of: $0) }.map { table.rect(ofRow: $0).minY - scroll.contentView.bounds.minY }
        (items, gaps) = (list.items(review), list.gaps(review))
        isSelecting = true
        defer { isSelecting = false }
        table.reloadData()
        let rows = IndexSet(items.indices.filter { chosen.contains(items[$0]) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        guard items != before, let top, let current, let row = items.firstIndex(of: current) else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(table.rect(ofRow: row).minY - top, max(0, table.bounds.height - scroll.contentView.bounds.height)))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// How a row looks.
    func look(_ item: ReviewList.Item) -> ReviewRowLook {
        var look = ReviewRowLook()
        switch item {
        case .teaser:
            let teasers = review.teasers, now = review.opening
            (look.kind, look.isOn, look.isChanged) = (.teaser, !now.isEmpty, now != review.picks.opening)
            look.words = review.words(now.isEmpty ? teasers.first ?? [] : now)
            if !bleeped.teaser.isDisjoint(with: now) { look.bleeps = EditBleep.words(in: look.words, inOpening: true).map { NSRange($0, in: look.words) } }
            look.note = teasers.count > 1 ? now.isEmpty ? "\(teasers.count) to choose from" : "\((teasers.firstIndex(of: now) ?? 0) + 1) of \(teasers.count)" : ""
        case .gap(let first):
            let (head, words, why) = ReviewList.folded(review, gaps[first] ?? [first])
            (look.kind, look.note, look.words, look.why, look.isOpen, look.isOn) = (.gap, head, words, why, list.open.contains(first), false)
        case .reason(let place):
            let own = review.places[place]
            (look.kind, look.words, look.isDone) = (.reason, ReviewList.reason(review, own), isDone(place))
        case .line(let row):
            let own = review.rows[row]
            look.isOn = review.isOn(row)
            look.isStruck = !look.isOn && (review.picks.on[row] || list.kept.contains(row))
            look.isChanged = review.isChanged(row)
            look.time = run.begins[row].map(ReviewList.clock) ?? "–"
            look.words = ReviewList.name(review, row)
            look.note = own.line.takes.isEmpty || own.kind == .noise ? ReviewList.clock(review.length(of: row)) : ReviewList.takes(review, row)
            look.isWorthALook = list.view != .looks && review.places.enumerated().contains { $0.element.rows.contains(row) && !isDone($0.offset) }
            // Of a line that is in, a few words may be out.
            if look.isOn, own.line.ids.contains(where: review.choices.without.contains) { look.words = review.words(own.line.takes[review.choices.takes[row]].filter { !review.choices.without.contains($0) }) }
            if look.isOn, !bleeped.line.isDisjoint(with: own.line.ids) { look.bleeps = EditBleep.words(in: look.words, inOpening: false).map { NSRange($0, in: look.words) } }
            if list.view != .looks, row > 0, review.rows[row - 1].recording != own.recording { look.beginsClip = true }
        }
        return look
    }

    /// Whether a place needs no other look.
    private func isDone(_ place: Int) -> Bool { looked.contains(place) || ReviewList.isSettled(review, review.places[place]) }

    /// What stands at the bottom: how many places are worth a look.
    func say(_ text: String? = nil, for seconds: Double = 6) {
        toldTimer?.invalidate()
        let left = review.places.indices.filter { !isDone($0) }
        // What stands there for long says what to do. It has all the room there is.
        showMe.isHidden = left.isEmpty || (text != nil && seconds >= 15)
        fitTold()
        if let text {
            told.stringValue = text
            told.toolTip = text
            told.textColor = .labelColor
            toldTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.say() } }
            return
        }
        told.toolTip = nil
        told.textColor = .secondaryLabelColor
        if left.isEmpty { told.stringValue = review.places.isEmpty ? "" : "Every place that was worth a look is done." } else {
            // Heard with a little of what is around it, and a moment to decide.
            let seconds = left.reduce(0) { $0 + review.places[$1].rows.reduce(6) { $0 + min(15, review.length(of: $1)) } }, minutes = max(1, Int((seconds / 60).rounded()))
            told.stringValue = "\(left.count == review.places.count ? "" : "Still ")\(MixReport.count(left.count, "place")) \(left.count == 1 ? "is" : "are") worth a look, about \(MixReport.count(minutes, "minute"))."
        }
    }

    /// The message begins behind the button, or in its place, and breaks into another line before the pauses.
    private func fitTold() {
        tells.constant = showMe.isHidden ? 18 : 16 + showMe.fittingSize.width + 12
        told.preferredMaxLayoutWidth = max(100, pausesName.frame.minX - 16 - tells.constant)
    }

    // MARK: The row at hand

    /// Goes to a row: selects it, and shows its picture and its takes.
    func select(_ item: ReviewList.Item?, extending: Bool = false, shows: Bool = true, scrolls: Bool = true) {
        guard let item, let place = items.firstIndex(of: item) else { return }
        isSelecting = true
        if !extending || !table.selectedRowIndexes.contains(place) { table.selectRowIndexes([place], byExtendingSelection: extending) }
        isPlaces = false
        if scrolls {
            table.scrollRowToVisible(place)
            // Not right at the edge: what comes next is to be seen as well.
            if place + 1 < items.count { table.scrollRowToVisible(min(items.count - 1, place + 2)); table.scrollRowToVisible(place) }
            isAway = false
        }
        isSelecting = false
        current = item
        detail()
        if shows { picture() }
    }

    private var row: Int? { if case .line(let row) = current { return row } else { return nil } }
    /// The same as long as it is listed. After a search that has found nothing it is not, and no key changes what nobody can see.
    private var listed: ReviewList.Item? { current.flatMap { items.contains($0) ? $0 : nil } }

    /// Whether it plays and how fast, where in the film it is and where it is to stop. What was asked for last counts, also when that film is
    /// not there yet.
    private var isPlaying: Bool { pace != 0 }
    private var pace: Float { coming?.rate ?? screen.rate }
    private var moment: Double { coming?.seconds ?? screen.seconds }
    private var stop: Double? { coming.map(\.stop) ?? screen.stop }

    /// The lines a row of the list stands for: in a gap those that somebody may want back.
    private func rows(of item: ReviewList.Item?) -> [Int] {
        switch item {
        case .line(let row): return [row]
        case .gap(let first): let rows = gaps[first] ?? [first], worth = rows.filter { review.matters[$0] }; return worth.isEmpty ? rows : worth
        case .reason(let place): return review.places[place].rows
        default: return []
        }
    }

    /// The rows the keys are for: those that are selected, or while it plays the one that was just heard. Among lines that are selected a
    /// gap is only what lies between them.
    private var aimed: [Int] {
        if case .line(let heard) = justHeard { return [heard] }
        let chosen = table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }, lines = chosen.filter { if case .line = $0 { return true } else { return false } }
        let found = (lines.isEmpty ? chosen : lines).flatMap(rows)
        return found.isEmpty ? rows(of: listed) : found
    }

    /// What is being heard, for the checks.
    var audible: ReviewList.Item? {
        guard coming == nil, screen.isPlaying, !screen.isWaiting, let shown else { return nil }
        return shown.run.row(at: screen.seconds).map(ReviewList.Item.line) ?? .teaser
    }

    /// Whether the keys are for the teaser: it is at hand, or it was just heard, or it is heard because somebody has just chosen it.
    private var isAtTeaser: Bool {
        if part == .teaser, isPlaying, let shown, shown.run.row(at: moment) == nil { return true }
        return (justHeard ?? (table.selectedRowIndexes.count <= 1 ? listed : nil)) == .teaser
    }

    /// What the keys are for while it plays on. One that is pressed as a line ends is meant for that line, though the next one has begun.
    /// Nil when nothing plays or several rows are selected, and for a line that is not in this list: the one that is lit up counts then.
    private var justHeard: ReviewList.Item? {
        guard isPlaying, follows, table.selectedRowIndexes.count <= 1 else { return nil }
        let item = ProcessInfo.processInfo.systemUptime - hearing.since < 0.5 ? heardBefore ?? hearing.item : hearing.item
        return item.flatMap { items.contains($0) ? $0 : nil }
    }

    /// Puts at hand what a key is meant for that is pressed as a line ends.
    private func settleHeard() { if let heard = justHeard, heard != current { select(heard, shows: false) } }

    /// The keyboard is for the list again, after words were looked for.
    private func giveKeys() { if window.firstResponder !== table { window.makeFirstResponder(table) } }

    // MARK: Pictures

    /// Shows the row at hand, soon: with an arrow key held down only the last one is wanted.
    private func picture() {
        due?.invalidate()
        guard isOpen || !sources.isEmpty else { return }
        if isPlaying { film(); return }
        due = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.film() } }
    }

    /// The film for the row at hand and where in it the row is. One that is not in the video is shown as if it were.
    private func film() { play(from: 0, plays: isPlaying) }

    /// Shows the row at hand, from some seconds before it on. With `alone` it stops a little after it.
    private func play(from lead: Double, plays: Bool, alone: Bool = false) {
        due?.invalidate()
        let rows = rows(of: current), isOut = rows.contains { !review.isOn($0) }, wanted = isOut ? review.run(with: rows) : run
        if plays, !isPlaying, isOpening(rows) { wish = (current, { [weak self] in self?.play(from: lead, plays: true, alone: alone) }); return }
        let begin = rows.compactMap { wanted.begins[$0] }.min() ?? 0, end = rows.compactMap { wanted.ends[$0] }.max()
        // A line that is not in the video is only played by itself: after it the video goes on as it is.
        let stop = (alone || isOut) && plays ? end.map { min(wanted.seconds, $0 + 1.2) } : nil
        show(wanted, at: max(0, begin - lead), plays: plays, until: stop)
    }

    /// The glimpse, and how the video begins after it.
    private func playTeaser() {
        show(run, at: 0, plays: true, until: (run.order.first?.begin ?? 0) + 2)
        part = .teaser
    }

    /// Whether the footage of some lines is still being opened.
    private func isOpening(_ rows: [Int]) -> Bool { opening > 0 && !isOpen && absent == nil && (sources.isEmpty || rows.contains { sources[review.rows[$0].recording] == nil }) }

    private func show(_ wanted: EditReview.Run, at seconds: Double, plays: Bool, until stop: Double? = nil) {
        // A picture that was still to come is not wanted any more. It would play on past where this is to stop.
        due?.invalidate()
        // What plays goes on at the pace it has. After a stop it is the speed that is set.
        let rate = plays ? pace > 0 ? pace : speed : 0
        if plays { (hearing, heardBefore, isAway) = ((nil, 0), nil, false); follow(stop == nil) }
        (isBehind, part, wish) = (false, nil, nil)
        guard !sources.isEmpty else { return }
        // The last line has gone.
        guard wanted.seconds > 0 else {
            filming += 1
            (shown, coming) = (nil, nil)
            screen.clear()
            waits(false)
            tick(0)
            playing()
            return
        }
        if let shown, shown.pieces == wanted.pieces {
            if coming != nil { coming = (seconds, rate, stop) } else { screen.seek(to: seconds) }
            if coming == nil, plays { screen.play(rate, until: stop) } else if !plays, screen.isPlaying { screen.pause() }
            tick(seconds)
            playing()
            return
        }
        shown = (wanted.pieces, wanted)
        coming = (seconds, rate, stop)
        filming += 1
        let mine = filming, shoot = review.shoot, sources = sources, sounds = sounds
        if !plays { screen.pause() }
        tick(seconds)
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard self != nil else { return }
            let film = ReviewFilm.make(wanted.pieces, shoot, sources: sources, heard: sounds)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.filming == mine, let start = self.coming else { return }
                self.coming = nil
                self.screen.show(film, at: start.seconds, rate: start.rate, until: start.stop)
                self.playing()
            }
        }
    }

    /// Stops the sound, also that of a film that is still to come.
    private func pause() {
        coming?.rate = 0
        screen.pause()
    }

    /// Goes on at another pace, or the other way.
    private func turn(to rate: Float) {
        if coming != nil { coming!.rate = rate } else { screen.turn(to: rate) }
        playing()
    }

    /// Whether the row at hand goes along with the sound from here on. What was selected for a place is over with that.
    private func follow(_ isFollowing: Bool) {
        follows = isFollowing
        if follows, isPlaces { select(current, shows: false, scrolls: false) }
    }

    private func tick(_ seconds: Double) {
        let all = shown?.run.seconds ?? run.seconds
        // What is still to come is the same in both. A single line that is listened to is another matter.
        clock.stringValue = isBehind && follows ? "\(ReviewList.clock(seconds + run.seconds - all)) of \(ReviewList.clock(run.seconds))" : "\(ReviewList.clock(seconds)) of \(ReviewList.clock(all))"
    }

    /// The button shows what it does.
    private func playing() {
        let isPlaying = isPlaying
        playButton.image = ReviewLook.symbol(isPlaying ? "pause.fill" : "play.fill", 20)
        playButton.setAccessibilityLabel(isPlaying ? "Pause" : "Play")
        speedButton.title = "\(String(format: "%g", isPlaying ? pace : speed).replacingOccurrences(of: "-", with: "−"))×"
    }

    private func heard(_ seconds: Double) {
        // The film before that one is still heard for a moment.
        guard coming == nil else { return }
        tick(seconds)
        guard screen.isPlaying, let shown else { return }
        // After a change it goes on a little before the line that comes next. The one before that is not what is heard.
        let row = shown.run.row(at: seconds + (pace > 0 ? 0.06 : 0)), item = row.map(ReviewList.Item.line) ?? .teaser, now = ProcessInfo.processInfo.systemUptime
        guard item != hearing.item || hearing.since == 0 else {
            // Of two lines that say the same, the one that is heard is at hand, a moment after it has begun.
            if case .place(let place) = part, let row, review.places[place].rows.contains(row), item != current, now - hearing.since > 0.5, table.selectedRowIndexes.count <= 1 { select(item, shows: false, scrolls: !isAway) }
            return
        }
        // Nobody has heard what was only brushed, at a join or as the sound turned round.
        if hearing.since == 0 || now - hearing.since > 0.3 { heardBefore = hearing.item }
        hearing = (item, now)
        guard follows else { return }
        if let place = place(of: item) { played.insert(place) }
        // Several that somebody has selected stay selected.
        if item != current, table.selectedRowIndexes.count <= 1, items.contains(item) { select(item, shows: false, scrolls: !isAway) }
    }

    /// Somebody looks at another part of the list while it plays.
    @objc private func scrolled(_ notification: Notification) { if isPlaying { isAway = true } }

    private func stopped() {
        guard !isPlaying else { return }
        (hearing, heardBefore) = ((nil, 0), nil)
        // Now nobody hears a break, and the film can be the one of the video as it is.
        if isBehind, let old = shown?.run { show(run, at: follow(old, at: moment), plays: false) }
        playing()
    }

    /// Stops the sound.
    func quiet() {
        wish = nil
        guard isPlaying else { return }
        pause()
        stopped()
    }

    private func waits(_ isWaiting: Bool) {
        patience?.invalidate()
        guard isWaiting else { if isOpen { cover(absent) }; return }
        // A drive that was asleep needs a moment. Only a long one is worth a word.
        patience = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isOpen, self.screen.isWaiting { self.cover("Waiting for the drive…") } }
        }
    }

    /// A few words in place of the picture, or none.
    private func cover(_ text: String?) {
        veil.stringValue = text ?? ""
        veil.isHidden = text == nil
    }

    // MARK: Files

    /// Opens the footage. The row at hand has its picture first, and the rest follows.
    func open() {
        opening += 1
        let mine = opening, files = cut.job.files, first = row.map { review.rows[$0].recording } ?? 0
        guard !files.isEmpty else { return }
        absent = nil
        cover("Opening the footage…")
        Task.detached(priority: .userInitiated) { [weak self] in
            var found = [URL: ReviewFilm.Source]()
            if let one = await ReviewFilm.Source.open(files[min(first, files.count - 1)]) { found[files[min(first, files.count - 1)]] = one }
            await self?.opened(found, files, isAll: false, mine)
            let rest = Array(Set(files)).filter { found[$0] == nil }
            await withTaskGroup(of: (URL, ReviewFilm.Source?).self) { group in
                var waiting = rest.makeIterator()
                for _ in 0..<6 { if let file = waiting.next() { group.addTask { (file, await ReviewFilm.Source.open(file)) } } }
                for await (file, source) in group {
                    found[file] = source
                    if let file = waiting.next() { group.addTask { (file, await ReviewFilm.Source.open(file)) } }
                }
            }
            await self?.opened(found, files, isAll: true, mine)
        }
    }

    private func opened(_ found: [URL: ReviewFilm.Source], _ files: [URL], isAll: Bool, _ mine: Int) {
        guard opening == mine, !isOver else { return }
        let known = isAll ? sources.count : 0, was = shown, moment = moment, stop = stop, pace = pace
        sources = Dictionary(uniqueKeysWithValues: files.enumerated().compactMap { index, file in found[file].map { (index, $0) } })
        isOpen = isAll
        let gone = Set(files).filter { found[$0] == nil }.count, isNone = gone == Set(files).count
        absent = isAll && isNone ? "The footage is not there. Connect its drive to see and hear it. You can go on choosing meanwhile." : nil
        if isAll, isNone { wish = nil }
        cover(isAll ? absent : isNone ? "Opening the footage…" : nil)
        if isAll, gone > 0, !isNone { say("\(MixReport.count(gone, "clip")) could not be opened and \(gone == 1 ? "is" : "are") black here.") }
        // Nothing new came with the rest.
        guard !isAll || sources.count > known else { return }
        shown = nil
        // What plays goes on, with the clips that are there by now, and stops where it was to.
        if let wish, wish.item == current { wish.play() } else if isPlaying, let was {
            show(was.run, at: moment, plays: true, until: stop)
            if pace < 0 { turn(to: pace) }
        } else { picture() }
    }

    /// A drive is about to be ejected: nothing of it stays open. Or it is gone, or one came back.
    @objc func drivesChanged(_ notification: Notification) {
        guard let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, cut.job.files.contains(where: { $0.resolvingSymlinksInPath().path.hasPrefix(volume.path + "/") || $0.path.hasPrefix(volume.path + "/") }) else { return }
        if notification.name == NSWorkspace.didMountNotification { open(); return }
        letGo()
        (sources, isOpen) = ([:], false)
        playing()
        absent = "The drive with the footage is not connected. You can go on choosing meanwhile."
        cover(absent)
        // Something else may be using it, and then macOS keeps it. Once it is gone, what is on another drive can be played on.
        let mine = opening, files = cut.job.files, wait = notification.name == NSWorkspace.didUnmountNotification ? 0.2 : Self.ejects
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            let isThere = await Task.detached { files.contains { FileManager.default.fileExists(atPath: $0.path) } }.value
            if let self, self.opening == mine, !self.isOver, isThere { self.open() }
        }
    }
    /// Closes every file. Nothing that is still being opened or put together comes after this.
    private func letGo() {
        opening += 1
        filming += 1
        due?.invalidate()
        patience?.invalidate()
        (shown, coming, wish) = (nil, nil, nil)
        screen.clear()
    }

    /// After how many seconds a drive that is still there has not been ejected.
    static var ejects = 12.0

    // MARK: Changing

    /// Changes the cut, keeps it, and brings the window in line. `said` is what stands at the bottom for a moment, `lost` what stands there
    /// when nothing else does and there is no teaser any more. With `goesOn` false the caller plays something else.
    private func change(_ said: String? = nil, lost: String? = nil, goesOn: Bool = true, _ work: (inout EditReview) -> Void) {
        let before = review.choices, wasPlaying = isPlaying, moment = moment, stop = stop, pace = pace, old = shown?.run, hadTeaser = !review.opening.isEmpty, wasAway = isAway
        work(&review)
        giveKeys()
        guard review.choices != before else { return }
        // A line that came back and goes again stays in the list, as every line does that somebody takes out.
        list.kept.formUnion(review.rows.indices.filter { before.on[$0] && !review.isOn($0) && !review.picks.on[$0] })
        save()
        refresh()
        // The teaser goes with its line, and it comes back with it.
        let isLost = hadTeaser && review.opening.isEmpty && !review.choices.opening.isEmpty
        if let told = isLost ? said?.replacingOccurrences(of: "   ⌘Z", with: ", and the teaser with it   ⌘Z") ?? lost : said { say(told) }
        if current == nil || !items.contains(current!) { settleCurrent() }
        detail()
        guard goesOn else { return }
        guard wasPlaying, let old else { picture(); return }
        // Something that is over by now went or came back, or it has nothing to do with the line that is listened to: nobody hears a break.
        // Backwards, what is over is still to come.
        if pace > 0, run.ends(like: old, from: moment, fps: review.shoot.fps) || (!follows && stop.map { spares(old, moment, $0, before) } == true) { isBehind = shown?.pieces != run.pieces; return }
        let heard = old.row(at: moment)
        // It goes on where it was, or with what comes after the line that has just gone. A single place is over with that, but how the
        // lines around it sound without it is worth hearing.
        let next = follow(old, at: moment)
        if follows {
            show(run, at: next, plays: true)
            if pace < 0 { turn(to: pace) }
            // Whoever looks at another part of the list goes on doing that, and V and V again are for the same line.
            isAway = wasAway
            hearing = (heard.map(ReviewList.Item.line) ?? .teaser, 0)
        } else { show(run, at: max(0, next - 1.2), plays: true, until: min(run.seconds, next + 1.5)) }
    }

    /// Whether the last change was about nothing that is still to be heard before `stop`.
    private func spares(_ old: EditReview.Run, _ moment: Double, _ stop: Double, _ before: EditReview.Choices) -> Bool {
        let now = review.choices, words = before.without.symmetricDifference(now.without)
        guard before.pauses == now.pauses, before.opening == now.opening || moment >= old.order.first?.begin ?? 0 else { return false }
        return old.order.allSatisfy { begin, row in
            begin >= stop || (old.ends[row] ?? begin) <= moment || (before.on[row] == now.on[row] && before.takes[row] == now.takes[row] && words.isDisjoint(with: review.rows[row].line.ids))
        }
    }

    /// Where in the video as it is now a moment of the one before is.
    private func follow(_ old: EditReview.Run, at moment: Double) -> Double {
        // In the teaser. Without it, or with another one, the video begins.
        guard let row = old.row(at: moment), let place = old.order.firstIndex(where: { $0.row == row }) else { return old.pieces.filter(\.isOpening) == run.pieces.filter(\.isOpening) ? min(moment, run.seconds) : 0 }
        if let begin = run.begins[row], let end = run.ends[row] { return min(begin + moment - old.order[place].begin, max(begin, end)) }
        for next in old.order[place...] { if let begin = run.begins[next.row] { return max(0, begin - 0.05) } }
        return max(0, run.seconds - 1)
    }

    /// The row at hand is not listed any more: the nearest one takes its place.
    private func settleCurrent() {
        let place: Int?
        switch current {
        case .line(let row), .gap(let row): place = row
        case .reason(let number): place = review.places[number].rows.first
        default: place = nil
        }
        // Not a heading: there is nothing to see beside one, and nothing to choose.
        guard let place, let near = items.filter({ if case .reason = $0 { return false } else { return true } }).min(by: { away($0, place) < away($1, place) }) else { current = nil; select(items.first { if case .line = $0 { return true } else { return false } } ?? items.first, shows: false); return }
        select(near, shows: false)
    }

    private func away(_ item: ReviewList.Item, _ row: Int) -> Int {
        switch item {
        case .gap(let first) where gaps[first]?.contains(row) == true: return 0
        case .line(let other), .gap(let other): return abs(other - row) * 2 + (other > row ? 1 : 0)
        case .reason(let place): return abs(review.places[place].rows[0] - row) * 2 + 1
        case .teaser: return Int.max
        }
    }

    /// Puts everything down as it is. Also when the window has just come up: the picks that were looked at last are the ones that are
    /// offered the next time.
    func save() {
        let review = review, looked = looked, keep = keep
        saver.async { [weak self] in
            do { try keep(review, looked) } catch {
                let why = error.localizedDescription
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.say("Your changes could not be saved: \(why)", for: 15) } }
            }
        }
    }

    /// Puts rows into the video, or takes them out when all of them are in it.
    private func turn(_ rows: [Int], isOn: Bool? = nil) {
        guard !rows.isEmpty else { say("Select a line first."); return }
        let isOn = isOn ?? !rows.allSatisfy(review.isOn), changed = rows.filter { review.isOn($0) != isOn }
        guard !changed.isEmpty else { return }
        let words = changed.count == 1 ? quoted(changed[0]) : MixReport.count(changed.count, "line")
        let gap: Bool
        if case .gap = current { gap = true } else { gap = false }
        change("\(isOn ? "Back in" : "Out"): \(words)   ⌘Z") { $0.set(rows, isOn: isOn) }
        // What came back out of a gap is at hand now, all of it, and not what is left of the gap.
        if gap, isOn { select(together: changed, shows: !isPlaying) }
    }

    /// The words of a row, to name it by.
    private func quoted(_ row: Int) -> String { "“\(EditDialog.shortened(ReviewList.name(review, row), to: 50))”" }

    /// Takes out what is at hand. Unlike V it never puts anything back.
    private func takeOut() {
        if isAtTeaser { if !review.opening.isEmpty { tease([], plays: false) }; return }
        let aimed = aimed, rows = aimed.filter(review.isOn)
        guard !rows.isEmpty else { say(aimed.isEmpty ? "Select a line first." : "That is not in the video. V puts it back."); return }
        turn(rows, isOn: false)
    }

    /// Another take for the line at hand, and a listen to it with what comes before and after.
    private func take(_ number: Int) {
        giveKeys()
        guard let row, review.rows[row].line.takes.indices.contains(number) else { return }
        // A line that was out is in the video again with it. That is said, or somebody who only wanted to hear the take would not know.
        if review.choices.takes[row] != number || !review.isOn(row) {
            let back = review.isOn(row) ? nil : "Back in: “\(EditDialog.shortened(review.words(row, take: number), to: 50))”   ⌘Z"
            change(back, lost: "This take is too long for a teaser, so there is none now   ⌘Z", goesOn: false) { $0.choose(number, for: row) }
        }
        play(from: 1.2, plays: true, alone: true)
    }

    /// The take after or before the one that is chosen, among those somebody could use. Where there is only one of them the arrows go on into
    /// the false starts, and with ⇧ they always do.
    private func turnTake(_ step: Int, isEvery: Bool = false) {
        // While it plays, the line that has just ended is meant, if there is something to choose.
        if let heard = justHeard, heard != current {
            let choices: Int
            if case .line(let row) = heard { choices = review.rows[row].usable.count } else { choices = review.teasers.count }
            if choices > 1 { select(heard, shows: false) }
        }
        if case .teaser = current { turnTeaser(step); return }
        if case .gap(let first) = current { fold(first, isOpen: step > 0); return }
        guard case .line(let row) = listed, review.rows[row].kind == .line else { return }
        // In the order in which they stand beside the list.
        let usable = review.rows[row].usable, all = usable + review.rows[row].line.takes.indices.filter { !usable.contains($0) }, takes = isEvery || usable.count < 2 ? all : usable
        guard takes.count > 1 else { say("This was said only once."); return }
        let place = takes.firstIndex(of: review.choices.takes[row]) ?? (step > 0 ? -1 : takes.count)
        take(takes[(place + step + takes.count) % takes.count])
    }

    /// The next one of those whose lines are in the video as they are. With any other something would come back that somebody has taken out.
    private func turnTeaser(_ step: Int) {
        let teasers = review.teasers.filter { $0.allSatisfy(review.isIn) }
        guard !teasers.isEmpty else { say("The lines of these teasers are not in the video. A click on one brings its line back."); return }
        let place = teasers.firstIndex(of: review.opening)
        tease(teasers[place.map { ($0 + step + teasers.count) % teasers.count } ?? (step > 0 ? 0 : teasers.count - 1)])
    }

    /// Opens the video with these phrases, or with nothing. The list stays where it is: whoever finds the right line for it far down goes on
    /// from there.
    private func tease(_ ids: [Int], plays: Bool = true) {
        giveKeys()
        var back = review
        guard back.open(with: ids) else { say("A teaser is a glimpse of 12 seconds at most. This is longer."); return }
        if ids.isEmpty, !review.opening.isEmpty { teaserBefore = review.opening }
        let isHeard = plays && !ids.isEmpty
        if !isHeard, plays || !follows { pause() }
        let new = review.rows.indices.filter { back.isOn($0) && !review.isOn($0) }, isSeen = current == .teaser
        let said = ids.isEmpty ? "No teaser" : new.isEmpty ? isSeen ? nil : Self.opens(with: back.words(ids)) : "Back in for the teaser: \(new.count == 1 ? "“\(EditDialog.shortened(ReviewList.name(back, new[0]), to: 50))”" : MixReport.count(new.count, "line"))"
        change(said.map { "\($0)   ⌘Z" }, goesOn: !isHeard) { $0.open(with: ids) }
        if isHeard { playTeaser() }
    }

    private static func opens(with words: String) -> String { "The video opens with “\(EditDialog.shortened(words, to: 50))”" }

    private func fold(_ first: Int, isOpen: Bool) {
        guard let rows = gaps[first], list.open.contains(first) != isOpen else { return }
        if isOpen { list.open.formUnion(rows) } else { list.open.subtract(rows) }
        reload()
        // A gap with nothing but scraps in it is not there when it is closed.
        if let current, !items.contains(current) { settleCurrent() }
    }

    /// Not `undo`: the window itself answers to that name, before this gets it.
    @objc func undoChange(_ sender: Any?) { goBack(review.canUndo) { $0.undo() } }
    @objc func redoChange(_ sender: Any?) { goBack(review.canRedo) { $0.redo() } }

    private func goBack(_ canGo: Bool, _ work: (inout EditReview) -> [Int]) {
        guard canGo else { return }
        var rows = [Int]()
        let teaser = review.opening
        pause()
        change { rows = work(&$0) }
        // What has changed is shown, wherever it is. Other pauses are everywhere, and nobody has to leave a line for the teaser.
        if let first = rows.first { go(to: first) }
        if review.opening != teaser { say(review.opening.isEmpty ? "No teaser" : Self.opens(with: review.words(review.opening))) }
    }

    /// Goes to a line, and opens the gap it is in.
    private func go(to row: Int, shows: Bool = true) {
        if !items.contains(.line(row)) {
            if !list.search.isEmpty { search.stringValue = ""; list.search = "" }
            reload()
            if !items.contains(.line(row)), list.view != .video { list.view = .video; views.selectedSegment = 0; reload() }
            if !items.contains(.line(row)) {
                for gap in gaps.values where gap.contains(row) { list.open.formUnion(gap) }
                reload()
            }
            // A scrap in no gap that is listed.
            if !items.contains(.line(row)) { list.view = .all; views.selectedSegment = ReviewList.View.all.rawValue; reload() }
        }
        select(.line(row), shows: shows)
    }

    /// Goes to the line somebody was at in a project that was made of these picks.
    func go(to spot: EditReview.Spot) {
        guard let row = review.row(at: spot) else { return }
        quiet()
        go(to: row)
    }

    @objc func startOver(_ sender: Any?) {
        change("As it was picked   ⌘Z") { $0.startOver() }
        list.kept = []
        reload()
        if current == nil || !items.contains(current!) { settleCurrent(); if !isPlaying { picture() } }
    }
    @objc func turnSelected(_ sender: Any?) { if isAtTeaser { turnTeaserOnOrOff() } else { turn(aimed) } }
    @objc func takeAfter(_ sender: Any?) { turnTake(1) }
    @objc func takeBefore(_ sender: Any?) { turnTake(-1) }
    @objc func useAsTeaser(_ sender: Any?) {
        guard let row = aimed.first else { say("Select a line first."); return }
        guard review.rows[row].kind == .line else { say("Only something that is said can be the teaser."); return }
        // Without the words that were left out of the line. With none left it would mean no teaser at all.
        let words = review.rows[row].line.takes[review.choices.takes[row]].filter { review.phrase($0)?.isSilent == false && !review.choices.without.contains($0) }
        if !words.isEmpty { tease(words) }
    }

    /// Back with the one there was, or else with the first one whose lines are in the video, or else with the first one there is.
    private func turnTeaserOnOrOff() {
        let teasers = review.teasers
        tease(review.opening.isEmpty ? teasers.first { $0 == teaserBefore && $0.allSatisfy(review.isIn) } ?? teasers.first { $0.allSatisfy(review.isIn) } ?? teasers.first ?? [] : [], plays: false)
    }

    // MARK: Places worth a look

    /// The place the row at hand belongs to. No line is in two of them.
    private var placeAtHand: Int? { place(of: current) }

    private func place(of item: ReviewList.Item?) -> Int? {
        switch item {
        case .reason(let place): return place
        case .line(let row): return review.places.firstIndex { $0.rows.contains(row) }
        default: return nil
        }
    }

    /// On to the next one that nobody has looked at. The one that is left is looked at with that, and all right as it is. One that was not
    /// played yet, because somebody has just come to it in the list, is played first.
    @objc func nextPlace(_ sender: Any?) {
        settleHeard()
        leavePlace()
    }

    private func leavePlace() {
        let place = placeAtHand
        if let place, !isDone(place), !played.contains(place) { go(toPlace: place); return }
        if let place, !looked.contains(place) { looked.insert(place); save(); refresh() }
        guard let next = ReviewList.place(review, after: place, row: rows(of: current).first, isDone: isDone) else {
            quiet()
            say(review.places.isEmpty ? "No place stands out in this one." : "That was the last one. \(ReviewList.clock(run.seconds)) now, \(ReviewList.clock(cut.seconds)) as it was picked.")
            return
        }
        go(toPlace: next)
    }

    @objc func placeBefore(_ sender: Any?) {
        if let place = ReviewList.place(review, after: placeAtHand, row: rows(of: current).first, backwards: true) { go(toPlace: place) }
    }

    private func go(toPlace place: Int) {
        giveKeys()
        let rows = review.places[place].rows
        // Not shown here: `listen` begins a little before it, and stops after it.
        go(to: rows[0], shows: false)
        // Of two lines that say the same, V is for the one that is heard. The other one can be far away.
        if review.places[place].kind != .twice {
            // They can lie in two clips, and then in two gaps.
            let closed = rows.filter { !items.contains(.line($0)) }
            if !closed.isEmpty {
                for gap in gaps.values where closed.contains(where: gap.contains) { list.open.formUnion(gap) }
                reload()
            }
            select(together: rows, shows: false)
        }
        listen(place)
    }

    /// Selects several lines that belong together. The first one is at hand.
    private func select(together rows: [Int], shows: Bool) {
        guard let first = rows.first else { return }
        select(.line(first), shows: false)
        for row in rows.dropFirst() where items.contains(.line(row)) { select(.line(row), extending: true, shows: false, scrolls: false) }
        current = .line(first)
        isPlaces = table.selectedRowIndexes.count > 1
        detail()
        if shows { picture() }
    }

    /// Plays a place with a little of what is around it. A line that went is heard as if it were back.
    private func listen(_ place: Int) {
        let rows = review.places[place].rows, isOut = rows.contains { !review.isOn($0) }, wanted = isOut ? review.run(with: rows) : run
        // Nobody has heard it before it plays.
        if !isPlaying, isOpening(rows) { wish = (current, { [weak self] in self?.listen(place) }); return }
        played.insert(place)
        guard let begin = rows.compactMap({ wanted.begins[$0] }).min() else { return }
        // Two lines that say the same can lie minutes apart. The first is heard to its end, and the second with a click.
        let end = wanted.ends[rows[0]].map { first in rows.compactMap { wanted.ends[$0] }.filter { $0 - first < 30 }.max() ?? first } ?? begin
        show(wanted, at: max(0, begin - 1.5), plays: true, until: min(wanted.seconds, end + 1.2))
        part = .place(place)
    }

    @objc private func answered(_ sender: NSButton) { answer(sender.tag) }

    /// Says what is to become of a place, by the number of the answer, and goes on to the next one.
    private func answer(_ number: Int) {
        guard let place = placeAtHand else { return }
        let own = review.places[place], answers = ReviewList.answers(own)
        guard answers.indices.contains(number) else { return }
        let answer = answers[number], rows = Dictionary(own.rows.map { ($0, answer.rows.contains($0) ? answer.isOn : review.picks.on[$0]) }, uniquingKeysWith: { first, _ in first })
        looked.insert(place)
        let words = own.rows.count == 1 || own.kind == .twice ? quoted(answer.rows.first ?? own.rows[0]) : MixReport.count(own.rows.count, "line")
        let before = review.choices, hadTeaser = !review.opening.isEmpty
        change(goesOn: false) { $0.set(rows) }
        let isLost = hadTeaser && review.opening.isEmpty
        // The mark alone is worth keeping too.
        if review.choices == before { save(); refresh() }
        leavePlace()
        if review.choices != before { say("\(answer.rows.isEmpty ? "As it was picked" : answer.isOn ? "Back in" : "Out"): \(words)\(isLost ? ", and the teaser with it" : "")   ⌘Z") }
    }

    // MARK: Beside the list

    /// Shows what there is to know and to choose of the row at hand. As long as it is the same one, what was scrolled to stays under the
    /// pointer: a second click at the same place would choose another take otherwise.
    private func detail() {
        let offset = detailed == current ? detailScroll.contentView.bounds.minY : 0, before = takesHead?.frame.minY
        (detailed, takesHead) = (current, nil)
        for view in details.arrangedSubviews { view.removeFromSuperview() }
        let width = max(300, detailScroll.contentView.bounds.width - 6)
        func add(_ view: NSView, after gap: CGFloat = 6) {
            if let last = details.arrangedSubviews.last { details.setCustomSpacing(gap, after: last) }
            details.addArrangedSubview(view)
        }
        func head(_ text: String) { add(ReviewLook.label(text, .systemFont(ofSize: 11, weight: .semibold)), after: 14) }
        func card(_ text: String, _ foot: String, isChosen: Bool, isPale: Bool = false, _ work: @escaping () -> Void) {
            let card = ReviewCard(text, foot: foot, isChosen: isChosen, isPale: isPale, width: width)
            card.chosen = work
            add(card)
            card.widthAnchor.constraint(equalTo: details.widthAnchor, constant: -6).isActive = true
        }
        defer {
            var top = 0.0
            if offset > 0 {
                detailScroll.layoutSubtreeIfNeeded()
                // A line above the takes comes and goes with one that needs a bleep.
                let moved = before.flatMap { before in takesHead.map { $0.frame.minY - before } } ?? 0
                top = min(max(0, offset + moved), max(0, details.frame.height - detailScroll.contentView.bounds.height))
            }
            detailScroll.contentView.scroll(to: NSPoint(x: 0, y: top))
            detailScroll.reflectScrolledClipView(detailScroll.contentView)
        }
        switch current {
        case .teaser:
            head("TEASER, THE GLIMPSE AT THE VERY START")
            add(ReviewLook.text("Any other line can be it as well: select the line and press T.", ReviewLook.small, .secondaryLabelColor, width: width), after: 3)
            if let told = bleeps(.teaser) { add(ReviewLook.text(told, ReviewLook.small, .systemRed, width: width)) }
            let now = review.opening
            for ids in review.teasers {
                let place = ids.first.flatMap(review.phrase).map { "\(review.shoot.recordings[$0.recording].name)" } ?? ""
                card("“\(review.words(ids))”", place, isChosen: ids == now) { [weak self] in self?.tease(ids) }
            }
            card("No teaser", "", isChosen: now.isEmpty) { [weak self] in self?.tease([]) }
        case .line(let row): detail(of: row, width, add, head, card)
        case .gap(let first):
            let count = rows(of: .gap(first)).count, them = count == 1 ? "it" : "all of them"
            add(ReviewLook.text("\(ReviewList.counted(review, gaps[first] ?? [first])) went here. " + (list.open.contains(first) ? "← closes this again, V puts \(them) back." : "→ opens this to choose, V puts \(them) back."), .systemFont(ofSize: 12), .secondaryLabelColor, width: width))
        default: break
        }
    }

    private func detail(of row: Int, _ width: CGFloat, _ add: (NSView, CGFloat) -> Void, _ head: (String) -> Void, _ card: (String, String, Bool, Bool, @escaping () -> Void) -> Void) {
        let own = review.rows[row], shoot = review.shoot
        func place(_ found: (recording: Int, second: Double, seconds: Double)) -> String { "\(shoot.recordings[found.recording].name) at \(ReviewList.clock(found.second))" }
        if let now = review.place(of: row, take: review.choices.takes.indices.contains(row) ? review.choices.takes[row] : 0) { add(ReviewLook.label("\(place(now)), \(String(format: "%.1f", now.seconds)) s"), 0) }
        if let told = bleeps(.line(row)) { add(ReviewLook.text(told, ReviewLook.small, .systemRed, width: width), 4) }
        if let number = placeAtHand {
            let place = review.places[number], given = isDone(number) ? ReviewList.answer(review, place) : nil
            add(ReviewLook.text(ReviewList.reason(review, place), .systemFont(ofSize: 13, weight: .medium), .systemOrange, width: width), 10)
            // The one that was given has a mark, so that whoever comes back sees what became of it.
            let buttons = NSStackView(views: ReviewList.answers(place).enumerated().map { index, answer in
                let button = ReviewLook.button(answer.title, self, #selector(answered))
                button.tag = index
                if given == index { button.image = ReviewLook.symbol("checkmark", 11, .semibold); button.imagePosition = .imageLeading }
                return button
            })
            buttons.spacing = 8
            add(buttons, 8)
        }
        let usable = own.usable
        if usable.count > 1 || (usable.count == 1 && own.line.takes.count > 1) {
            head(usable.count > 1 ? "TAKES, IN THE ORDER THEY WERE SAID" : "SAID MORE THAN ONCE")
            takesHead = details.arrangedSubviews.last
            for (number, take) in usable.enumerated() {
                let found = review.place(of: row, take: take), length = found.map { String(format: "%.1f s, ", $0.seconds) + place($0) } ?? ""
                card(review.words(row, take: take), "Take \(number + 1), \(length)\(own.line.picked == take ? "  ·  picked" : "")", review.isOn(row) && review.choices.takes[row] == take, false) { [weak self] in self?.take(take) }
            }
            let rest = own.line.takes.indices.filter { !usable.contains($0) }
            if !rest.isEmpty {
                head(rest.count == 1 ? "A FALSE START" : "FALSE STARTS")
                for take in rest { card(review.words(row, take: take), review.place(of: row, take: take).map(place) ?? "", review.isOn(row) && review.choices.takes[row] == take, true) { [weak self] in self?.take(take) } }
            }
        }
        // A stretch of talk with one word too many.
        let parts = parts(of: row)
        if !parts.isEmpty {
            head("PARTS OF IT")
            for id in parts {
                let box = NSButton(checkboxWithTitle: review.words([id]), target: self, action: #selector(partClicked))
                box.tag = id
                box.state = review.isIn(id) ? .on : .off
                box.refusesFirstResponder = true
                box.lineBreakMode = .byTruncatingTail
                // Its words must not keep the window from getting smaller.
                box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                add(box, 4)
                box.trailingAnchor.constraint(lessThanOrEqualTo: details.trailingAnchor, constant: -6).isActive = true
            }
        }
    }

    /// The sentences the take of a row is made of, when there are several: each can go by itself.
    private func parts(of row: Int) -> [Int] {
        let own = review.rows[row], take = review.choices.takes[row], parts = own.line.takes.indices.contains(take) ? own.line.takes[take].filter { review.phrase($0)?.isSilent == false } : []
        return parts.count > 1 ? parts : []
    }

    /// Which words of a row nobody will hear in the project. Here they are heard as they were said.
    private func bleeps(_ item: ReviewList.Item) -> String? {
        let look = look(item), words = look.bleeps.compactMap { Range($0, in: look.words).map { "“\(look.words[$0].trimmingCharacters(in: .punctuationCharacters))”" } }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return words.isEmpty ? nil : "Gets a bleep in the project: \(words.joined(separator: ", "))"
    }

    @objc private func partClicked(_ sender: NSButton) { turn(part: sender.tag, isOn: sender.state == .on) }
    @objc func partByMenu(_ sender: NSMenuItem) { turn(part: sender.tag, isOn: !review.isIn(sender.tag)) }

    private func turn(part id: Int, isOn: Bool) { change("\(isOn ? "Back in" : "Out"): “\(EditDialog.shortened(review.words([id]), to: 50))”   ⌘Z") { $0.set(phrase: id, isOn: isOn) } }

    // MARK: Buttons

    @objc private func viewChosen(_ sender: Any?) { show(ReviewList.View(rawValue: views.selectedSegment) ?? .video) }
    @objc func viewByMenu(_ sender: NSMenuItem) { show(ReviewList.View(rawValue: sender.tag) ?? .video) }

    /// Lists another view, at the line that is at hand.
    func show(_ view: ReviewList.View) {
        list.view = view
        views.selectedSegment = view.rawValue
        if !list.search.isEmpty { (list.search, search.stringValue) = ("", "") }
        reload()
        // What plays goes on.
        if let current, items.contains(current) { select(current, shows: false) } else { settleCurrent(); if !isPlaying { picture() } }
        window.makeFirstResponder(table)
    }

    @objc private func searched(_ sender: Any?) {
        guard list.search != search.stringValue else { return }
        list.search = search.stringValue
        reload()
        if !list.search.isEmpty { told.stringValue = items.isEmpty ? "Nobody said that." : "\(MixReport.count(items.count, "line")) with “\(EditDialog.shortened(list.search, to: 30))”." } else { say() }
        // What plays goes on while somebody types. After the search, a line that was found is shown where it is in the video, also in a gap.
        if let current, items.contains(current) { select(current, shows: false) } else if list.search.isEmpty, let row { go(to: row, shows: !isPlaying) } else if let first = items.first { select(first, shows: !isPlaying) }
    }

    @objc func find(_ sender: Any?) { window.makeFirstResponder(search) }

    @objc func pausesByMenu(_ sender: NSMenuItem) {
        pauses.selectItem(at: sender.tag)
        pausesChosen(nil)
    }

    @objc private func pausesChosen(_ sender: Any?) {
        guard let value = (pauses.selectedItem?.representedObject as? String).flatMap(EditReview.Pauses.init) else { return }
        quiet()
        change("Pauses: \(pauses.titleOfSelectedItem?.lowercased() ?? "")   ⌘Z") { $0.pause(value) }
    }

    @objc func playOrPause(_ sender: Any?) {
        giveKeys()
        if isPlaying { quiet(); return }
        // From where it was stopped, as long as that is still what is at hand. Otherwise from its beginning.
        let mine = aimed.isEmpty ? rows(of: current) : aimed
        guard let shown, shown.run.row(at: moment + 0.02).map(mine.contains) ?? (current == .teaser), moment < shown.run.seconds - 0.2 else { play(from: 0, plays: true); return }
        if shown.pieces == run.pieces { show(run, at: moment, plays: true) }
        // A line that went is heard as if it were back, and only to its end.
        else if let stop, moment < stop - 0.2, shown.pieces == review.run(with: mine).pieces { show(shown.run, at: moment, plays: true, until: stop) } else { play(from: 0, plays: true) }
    }

    @objc private func changeSpeed(_ sender: Any?) {
        giveKeys()
        // On from what the button shows, which L may have changed.
        let from = pace > 0 ? pace : speed
        speed = from >= 2 ? 1 : from + 0.5
        if isPlaying { turn(to: speed) } else { playing() }
    }

    /// L is for a moment: after a stop it plays at the speed that is set again.
    @objc func faster(_ sender: Any?) {
        guard isPlaying else { playOrPause(nil); return }
        turn(to: pace > 0 ? min(3, pace + 0.5) : speed)
    }

    @objc func backwards(_ sender: Any?) {
        giveKeys()
        guard shown != nil, coming == nil else { return }
        // Away from where it was to stop, and maybe from the line as well.
        if !follows || !isPlaying { (hearing, heardBefore, isAway) = ((nil, 0), nil, false); follow(true) }
        part = nil
        // What went a moment ago is still in this film, and nobody is to hear it again.
        if isBehind, let old = shown?.run { show(run, at: follow(old, at: moment), plays: true); turn(to: -1); return }
        screen.play(screen.rate < 0 ? max(-4, screen.rate * 2) : -1)
        playing()
    }

    @objc private func lineBefore(_ sender: Any?) { move(-1) }
    @objc private func lineAfter(_ sender: Any?) { move(1) }

    /// To the next line, over headings. What plays goes on from there.
    private func move(_ step: Int) {
        giveKeys()
        guard let current, var place = items.firstIndex(of: current) else { return }
        repeat { place += step } while items.indices.contains(place) && { if case .reason = items[place] { return true } else { return false } }()
        guard items.indices.contains(place) else { return }
        select(items[place])
    }

    private func clicked(_ place: Int, _ event: NSEvent) {
        guard items.indices.contains(place) else { return }
        if case .gap(let first) = items[place], event.modifierFlags.intersection([.command, .shift]).isEmpty {
            // Twice is once: it would be closed again.
            guard event.clickCount == 1 else { return }
            current = items[place]
            fold(first, isOpen: !list.open.contains(first))
            detail()
            return
        }
        // Twice: from there on.
        if event.clickCount == 2 { select(items[place], shows: false); play(from: 0, plays: true) }
    }

    // MARK: Leaving

    @objc func makeProject(_ sender: Any?) {
        guard !isLeaving, !isOver else { return }
        guard run.seconds > 0 else { say("There is nothing in the video."); return }
        quiet()
        (isLeaving, make.isEnabled, disabledClips.isEnabled) = (true, false, false)
        // A drive that is asleep takes seconds to say what is on it.
        let missing = missing, job = cut.job, pieces = run.pieces, choices = review.choices
        Task.detached { [weak self] in
            let what = await missing(job, pieces)
            await self?.make(without: what, job, for: choices)
        }
    }

    private func make(without missing: AIEdit.Missing?, _ job: AIEdit.Job, for choices: EditReview.Choices) {
        guard !isOver else { return }
        (isLeaving, make.isEnabled, disabledClips.isEnabled) = (false, run.seconds > 0, true)
        guard choices == review.choices else {
            say("Your picks changed while the drive was being checked. Press Make Project again when ready.", for: 12)
            return
        }
        switch missing {
        case .footage(let clips): say(clips.isEmpty ? "Connect the drive with the footage first. If it has another name now, close this window and choose \(review.style.way), on the same clips again." : "Connect the drive with \(AIEdit.listed(clips)) first, or take out what is from there.", for: 15)
        case .library: say("Connect the drive with the library “\(job.home.library.deletingPathExtension().lastPathComponent)” first. If you have moved it, close this window and choose \(review.style.way), on the same clips again.", for: 15)
        case nil: leave(.make)
        }
    }

    /// Says why it closes in a few seconds. Nobody is there who could make the project.
    func goSoon(_ why: String) {
        quiet()
        (isLeaving, make.isEnabled) = (true, false)
        say(why, for: 60)
    }

    @objc func leaveForLater(_ sender: Any?) { leave(.later) }

    /// Every way out of the window goes through here. What was changed is on the disk before it is gone. When it cannot be put there, the
    /// window stays: no project is made of picks nobody has seen, and closing it says so once. `isForced` when it closes in any case.
    func leave(_ end: End, isForced: Bool = false) {
        guard !isOver else { return }
        let review = review, looked = looked, keep = keep
        var trouble: String?
        saver.sync { do { try keep(review, looked) } catch { trouble = error.localizedDescription } }
        if let trouble, !isForced, end == .make || !isWarned {
            isWarned = end == .later
            quiet()
            say(end == .make ? "No project was made, because your changes could not be saved: \(trouble)" : "Your last changes could not be saved. Press Later again to close anyway. \(trouble)", for: 60)
            return
        }
        isOver = true
        toldTimer?.invalidate()
        letGo()
        window.orderOut(nil)
        ended(trouble != nil ? .unsaved : end)
    }

    // MARK: Keys

    /// Whether a key meant something.
    private func pressed(_ event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control]), isShift = event.modifierFlags.contains(.shift)
        guard held.isEmpty else { return false }
        // One that is held down goes through the lines or the pages and does nothing else: Tab would tick off every place there is.
        if event.isARepeat, ![125, 126].contains(event.keyCode) { return ![115, 116, 119, 121].contains(event.keyCode) }
        switch event.keyCode {
        case 49: playOrPause(nil)
        case 48: isShift ? placeBefore(nil) : nextPlace(nil)
        case 123: turnTake(-1, isEvery: isShift)
        case 124: turnTake(1, isEvery: isShift)
        case 125 where !isShift: move(1)
        case 126 where !isShift: move(-1)
        case 51, 117: takeOut()
        case 53:
            if isPlaying || wish != nil { quiet() } else if !list.search.isEmpty { search.stringValue = ""; searched(nil) }
        // Return says that a place is all right as it is, as Tab does. It never makes the project: it is pressed too easily for that.
        case 36, 76: if place(of: justHeard ?? current) != nil { nextPlace(nil) } else { say("⌘↩ makes the project.") }
        default:
            // A keyboard with other letters on it has them in the same places.
            let typed = event.charactersIgnoringModifiers?.lowercased(), places: [UInt16: String] = [9: "v", 17: "t", 38: "j", 40: "k", 37: "l", 44: "/"]
            switch typed?.first?.isASCII == true ? typed : places[event.keyCode] {
            case "v": turnSelected(nil)
            case "t": useAsTeaser(nil)
            case "j": backwards(nil)
            case "k": quiet()
            case "l": faster(nil)
            case "/":
                settleHeard()
                if let place = placeAtHand { listen(place) } else if current == .teaser, !review.opening.isEmpty { playTeaser() } else { play(from: 1.2, plays: true, alone: true) }
            default: return false
            }
        }
        return true
    }
}

// MARK: - The list

extension ReviewWindow: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard items.indices.contains(row) else { return 30 }
        let width = scroll.contentView.bounds.width
        if width != measured { (measured, heights) = (width, [:]) }
        var look = look(items[row])
        // Neither the time nor the box nor a color changes how much room it needs.
        (look.time, look.isChanged, look.isWorthALook, look.beginsClip, look.isOn, look.isStruck, look.isOpen, look.bleeps) = ("", false, false, false, true, false, false, [])
        if let known = heights[look] { return known }
        let height = ReviewRowView.height(look, width: width)
        heights[look] = height
        return height
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let name = NSUserInterfaceItemIdentifier("row"), view = tableView.makeView(withIdentifier: name, owner: nil) as? ReviewRowView ?? ReviewRowView(frame: .zero)
        view.identifier = name
        let item = items[row], look = look(item)
        view.show(look)
        view.checked = { [weak self] in
            guard let self else { return }
            // The row stays under the pointer. While the list goes along with the sound it stays with that: V is for what is lit up.
            if !(self.isPlaying && self.follows) { self.select(item, shows: false, scrolls: false) }
            if case .line(let row) = item { self.turn([row]) } else if item == .teaser { self.turnTeaserOnOrOff() }
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel(spoken(look))
        return view
    }

    /// A row in one sentence, for whoever hears the window.
    private func spoken(_ look: ReviewRowLook) -> String {
        switch look.kind {
        case .gap: return "\(look.note): \(look.words). \(look.why)"
        case .reason: return look.words
        case .teaser: return "Teaser, \(look.isOn ? "in the video" : "left out"): \(look.words). \(look.note)"
        case .line: return [look.isOn ? "In the video at \(look.time)" : look.isStruck ? "Taken out" : "Not in the video", look.words, look.note, look.isChanged ? "changed" : "", look.isWorthALook ? "worth a look" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ReviewRowGround() }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard items.indices.contains(row) else { return false }
        if case .reason = items[row] { return false }
        return true
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSelecting else { return }
        let rows = table.selectedRowIndexes
        // Of several the one that was clicked last is at hand.
        let place = table.clickedRow >= 0 && rows.contains(table.clickedRow) ? table.clickedRow : rows.last
        guard let place, items.indices.contains(place) else { return }
        (current, isPlaces) = (items[place], false)
        detail()
        picture()
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        guard scroll.contentView.bounds.width != measured else { return }
        // At once. While a row grows slowly and gets narrower as well, its words keep the old height, and their end is cut off for good.
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
        NSAnimationContext.endGrouping()
    }
}

// MARK: - The window

extension ReviewWindow: NSWindowDelegate, NSSearchFieldDelegate, NSMenuItemValidation, NSMenuDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool { leave(.later); return false }

    func windowDidResize(_ notification: Notification) {
        guard !isOver else { return }
        detail()
        window.contentView?.layoutSubtreeIfNeeded()
        fitTold()
    }

    /// The parts of the line at hand, for whoever has no hand on the mouse.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for id in row.map(parts) ?? [] {
            let item = NSMenuItem(title: EditDialog.shortened(review.words([id]), to: 60), action: #selector(partByMenu), keyEquivalent: "")
            (item.target, item.tag, item.state) = (self, id, review.isIn(id) ? .on : .off)
            menu.addItem(item)
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "This Line Has No Parts", action: nil, keyEquivalent: "") }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        // From the words that are looked for to the lines that were found. With none, what is typed next is still for the search.
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            if !items.isEmpty { window.makeFirstResponder(table) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            search.stringValue = ""
            searched(nil)
            window.makeFirstResponder(table)
            return true
        default: return false
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoChange): return review.canUndo
        case #selector(redoChange): return review.canRedo
        case #selector(startOver): return review.changes > 0
        case #selector(nextPlace), #selector(placeBefore): return !review.places.isEmpty
        case #selector(takeAfter), #selector(takeBefore): return row.map { review.rows[$0].line.takes.count > 1 } ?? (current == .teaser)
        case #selector(viewByMenu):
            item.state = item.tag == list.view.rawValue ? .on : .off
            return ReviewList.View(rawValue: item.tag).map(has) == true
        case #selector(pausesByMenu):
            item.state = item.tag == pauses.indexOfSelectedItem ? .on : .off
            return true
        default: return true
        }
    }
}
