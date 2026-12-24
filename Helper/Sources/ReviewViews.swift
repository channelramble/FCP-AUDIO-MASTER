import AppKit

/// The parts the review window is made of. None of them knows anything of a cut: they show what they are given and tell of clicks.

/// Measures and sizes that several of them share.
enum ReviewLook {
    static let words = NSFont.systemFont(ofSize: 14), small = NSFont.systemFont(ofSize: 11), digits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    /// A small text on one line.
    @MainActor static func label(_ text: String = "", _ font: NSFont = small, _ color: NSColor = .secondaryLabelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// A text of as many lines as it takes. No click on it takes the keyboard away from the list.
    @MainActor static func text(_ text: String, _ font: NSFont, _ color: NSColor, width: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.preferredMaxLayoutWidth = width
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// A button that leaves the keyboard with the list: Space and V would go to whatever was clicked last otherwise.
    @MainActor static func button(_ title: String, _ target: AnyObject?, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.refusesFirstResponder = true
        return button
    }

    static func symbol(_ name: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    /// Room for a text of this width. Texts are drawn with the same call that measures them, so that none is ever cut off.
    static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: NSSize(width: max(20, width), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }
}

/// A text of several lines, drawn as it was measured.
final class ReviewText: NSView {
    var text = NSAttributedString() { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading]) }
    /// A click on it is a click on the row it stands in.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// What a row of the list shows.
struct ReviewRowLook: Hashable {
    enum Kind { case line, gap, reason, teaser }
    var kind = Kind.line
    var isOn = true
    /// Taken out by the editor. What the picks had left out is only pale.
    var isStruck = false
    /// Put back, or changed to another take.
    var isChanged = false
    var isWorthALook = false
    var time = ""
    var words = ""
    /// The words among them that get a bleep in the project.
    var bleeps = [NSRange]()
    /// Behind the words: "take 2 of 3".
    var note = ""
    /// Under the words, or behind them in a thin row.
    var why = ""
    var isOpen = false
    /// A place that somebody has been to.
    var isDone = false
    /// Another clip begins with it.
    var beginsClip = false
}

/// A row of the list.
final class ReviewRowView: NSTableCellView {
    let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let time = ReviewLook.label("", ReviewLook.digits), note = ReviewLook.label(), arrow = NSImageView(), words = ReviewText()
    private(set) var look = ReviewRowLook()
    /// Told when its box was clicked, or the row itself where it can be opened.
    var checked: () -> Void = {}

    static let left: CGFloat = 92, right: CGFloat = 104

    override init(frame: NSRect) {
        super.init(frame: frame)
        check.refusesFirstResponder = true
        check.target = self
        check.action = #selector(clicked)
        time.alignment = .right
        note.alignment = .right
        arrow.contentTintColor = .tertiaryLabelColor
        for view in [check, time, words, note, arrow] as [NSView] { addSubview(view) }
        // The row says all of it in one sentence.
        for view in [check, time, words, note, arrow] as [NSView] { view.setAccessibilityElement(false) }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    @objc private func clicked() {
        // Whether the row is in the video is for the cut to say.
        check.state = look.isOn ? .on : .off
        checked()
    }

    /// The words as they are drawn.
    static func text(_ look: ReviewRowLook) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 1.5
        switch look.kind {
        case .line, .teaser:
            // What went is there to be read as well: whoever goes through the places worth a look decides by its words.
            var style: [NSAttributedString.Key: Any] = [.font: ReviewLook.words, .foregroundColor: look.isOn ? NSColor.labelColor : NSColor.secondaryLabelColor, .paragraphStyle: paragraph]
            if look.isStruck { style[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let text = NSMutableAttributedString(string: look.words, attributes: style)
            for range in look.bleeps { text.addAttribute(.foregroundColor, value: NSColor.systemRed, range: range) }
            if !look.why.isEmpty { text.append(NSAttributedString(string: "\n" + look.why, attributes: [.font: ReviewLook.small, .foregroundColor: NSColor.systemOrange, .paragraphStyle: paragraph])) }
            return text
        case .gap:
            // One line, whatever is in it.
            paragraph.lineBreakMode = .byTruncatingTail
            let text = NSMutableAttributedString(string: look.note + "  ", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph])
            text.append(NSAttributedString(string: look.words, attributes: [.font: ReviewLook.small, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph]))
            if !look.why.isEmpty { text.append(NSAttributedString(string: "  \(look.why)", attributes: [.font: ReviewLook.small, .foregroundColor: NSColor.systemOrange, .paragraphStyle: paragraph])) }
            return text
        case .reason:
            return NSAttributedString(string: (look.isDone ? "✓  " : "") + look.words, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: look.isDone ? NSColor.secondaryLabelColor : NSColor.systemOrange, .paragraphStyle: paragraph])
        }
    }

    static func height(_ look: ReviewRowLook, width: CGFloat) -> CGFloat {
        switch look.kind {
        case .gap: return 22
        case .reason: return ReviewLook.height(text(look), width: width - 28) + 18
        case .line, .teaser: return max(30, ReviewLook.height(text(look), width: width - left - right) + 13)
        }
    }

    func show(_ look: ReviewRowLook) {
        self.look = look
        check.isHidden = look.kind == .gap || look.kind == .reason
        check.state = look.isOn ? .on : .off
        time.stringValue = look.kind == .teaser ? "Teaser" : look.time
        note.stringValue = look.kind == .gap ? "" : look.note
        note.textColor = look.isChanged ? .systemBlue : .secondaryLabelColor
        arrow.isHidden = look.kind != .gap
        arrow.image = ReviewLook.symbol(look.isOpen ? "chevron.down" : "chevron.right", 9, .semibold)
        words.text = Self.text(look)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        switch look.kind {
        case .gap:
            arrow.frame = NSRect(x: 70, y: 5, width: 12, height: 12)
            words.frame = NSRect(x: Self.left, y: 4, width: width - Self.left - 12, height: 15)
        case .reason:
            words.frame = NSRect(x: 14, y: 12, width: width - 28, height: bounds.height - 16)
        case .line, .teaser:
            check.frame = NSRect(x: 12, y: 6, width: 18, height: 18)
            time.frame = NSRect(x: 32, y: 8, width: 50, height: 15)
            words.frame = NSRect(x: Self.left, y: 6, width: width - Self.left - Self.right, height: bounds.height - 11)
            note.frame = NSRect(x: width - Self.right + 4, y: 8, width: Self.right - 18, height: 15)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The seam between two clips.
        if look.beginsClip { NSColor.separatorColor.setFill(); NSRect(x: 12, y: 0, width: bounds.width - 24, height: 1).fill() }
        if look.isChanged { NSColor.systemBlue.setFill(); NSBezierPath(roundedRect: NSRect(x: 3, y: 6, width: 3, height: bounds.height - 12), xRadius: 1.5, yRadius: 1.5).fill() }
        if look.isWorthALook { NSColor.systemOrange.setFill(); NSBezierPath(ovalIn: NSRect(x: bounds.width - 11, y: 12, width: 6, height: 6)).fill() }
    }
}

/// The ground of a row: the one the editor is at stands out also while the window is not in front.
final class ReviewRowGround: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? NSColor.controlAccentColor.withAlphaComponent(0.38) : NSColor.white.withAlphaComponent(0.13)).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 7, yRadius: 7).fill()
    }
    /// The texts have their own colors on it.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// The list. It has the keyboard: every key that means something is told of first, and only the others are the table's.
final class ReviewTable: NSTableView {
    var pressed: (NSEvent) -> Bool = { _ in false }
    /// A click on a row, also on the one that is selected already.
    var rowClicked: (Int, NSEvent) -> Void = { _, _ in }

    override func keyDown(with event: NSEvent) { if !pressed(event) { super.keyDown(with: event) } }
    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        super.mouseDown(with: event)
        if row >= 0 { rowClicked(row, event) }
    }
    /// Without this, Tab went to the next button and never came to `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.keyCode == 48, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.performKeyEquivalent(with: event) }
        return pressed(event)
    }
}

/// One of several things to choose from: a take of a line, or a teaser. Clicking it chooses it.
final class ReviewCard: NSView {
    private let mark = NSImageView(), words = NSTextField(wrappingLabelWithString: ""), foot = ReviewLook.label()
    private let isChosen: Bool
    private var isOver = false { didSet { needsDisplay = true } }
    var chosen: () -> Void = {}

    /// `width` is what there is room for. Whoever puts it somewhere makes it that wide.
    init(_ text: String, foot line: String, isChosen: Bool, isPale: Bool = false, width: CGFloat) {
        self.isChosen = isChosen
        super.init(frame: .zero)
        mark.image = ReviewLook.symbol(isChosen ? "checkmark.circle.fill" : "circle", 15, .regular)
        mark.contentTintColor = isChosen ? .controlAccentColor : .tertiaryLabelColor
        words.stringValue = text
        words.font = .systemFont(ofSize: 13)
        words.textColor = isPale ? .secondaryLabelColor : .labelColor
        words.isSelectable = false
        words.preferredMaxLayoutWidth = width - 50
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        foot.stringValue = line
        for view in [mark, words, foot] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view); view.setAccessibilityElement(false) }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), mark.topAnchor.constraint(equalTo: topAnchor, constant: 8), mark.widthAnchor.constraint(equalToConstant: 18),
            words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 36), words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), words.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            foot.leadingAnchor.constraint(equalTo: words.leadingAnchor), foot.trailingAnchor.constraint(equalTo: words.trailingAnchor), foot.topAnchor.constraint(equalTo: words.bottomAnchor, constant: line.isEmpty ? 0 : 3),
            foot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        if line.isEmpty { foot.heightAnchor.constraint(equalToConstant: 0).isActive = true }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityValue(isChosen)
        setAccessibilityLabel([text, line].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        (isChosen ? NSColor.controlAccentColor.withAlphaComponent(0.2) : NSColor.white.withAlphaComponent(isOver ? 0.12 : 0.06)).setFill()
        shape.fill()
        if isChosen { NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke(); shape.stroke() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isOver = true }
    override func mouseExited(with event: NSEvent) { isOver = false }
    /// A click that brings the window to the front chooses nothing.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { chosen() } }
    override func accessibilityPerformPress() -> Bool { chosen(); return true }
}

/// The window. A key that means nothing here, as I and O do in Final Cut, makes no sound.
final class ReviewPane: NSWindow {
    override func noResponder(for selector: Selector) {}
}

/// The ground everything stands on, a little darker than windows are, so that the picture and the words stand out.
final class ReviewGround: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) { NSColor(white: 0.115, alpha: 1).setFill(); dirtyRect.fill() }
}

/// A view that grows downwards from its top.
final class ReviewStack: NSStackView {
    override var isFlipped: Bool { true }
}
