import AppKit
import AVFoundation

/// Checks for the window in which a cut is looked over before it becomes a project: what it lists, what its keys and buttons do, and
/// the film it plays. Nothing is shown and nothing is heard.
///
/// The films are made here: every frame carries its own number as black and white bars, and the sound says by its level which second it
/// is. So it can be read off a cut whether each frame of it is the right one.
/// Run: tests/run.zsh look
@main struct ReviewWindowTests {
    static var failures = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        lists()
        gaps()
        places()
        words()
        try window()
        try buttons()
        try await leaving()
        try await films()
        try await turned()
        print(failures == 0 ? "All checks of the review window passed." : "\(failures) checks FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: A cut

    static func shoot(_ seconds: [Double], mute: Set<Int> = [], start: RationalTime = RationalTime(0, 1)) -> EditShoot {
        var shoot = EditShoot(frame: RationalTime(100, 3000), width: 1920, height: 1080)
        for (index, length) in seconds.enumerated() {
            let asset = EditAsset(identifier: "file-\(index)", name: "IMG_\(index + 1)", start: start, length: RationalTime(Int64(length * 30), 30))
            shoot.recordings.append(.init(name: asset.name, asset: asset, media: MediaReference(identifier: asset.identifier), parts: [EditStretch(start: 0, end: length)], isMute: mute.contains(index)))
            shoot.seconds += length
        }
        return shoot
    }

    static func said(_ lines: [String], in recording: Int = 0, from first: Int = 1, pause: Double = 1) -> [EditPhrase] {
        var at = 1.0, out = [EditPhrase]()
        for (place, text) in lines.enumerated() {
            let words = text.split(separator: " ").map(String.init), length = max(0.5, Double(words.count) * 0.3), from = at
            out.append(EditPhrase(id: first + place, recording: recording, stretch: EditStretch(start: at, end: at + length), words: words.enumerated().map { SpokenWord(text: $1, start: from + Double($0) * 0.3, end: from + Double($0 + 1) * 0.3) },
                                  before: pause, after: pause, level: 0, peak: 0))
            at += length + pause
        }
        return out
    }

    /// Eight lines in two clips: 1 is a try of 2, 3 and 4 stay, 5 is a scrap, 6 went though it was said once, 7 was close, 8 is a try of 9.
    static func cut(_ change: (inout EditDecision) -> Void = { _ in }) -> EditReviews.Cut {
        let phrases = said(["This is the first lamp I ever bought.", "This is the very first lamp I ever bought.", "It costs forty dollars in the store.", "And it is made of brass.", "Uh.", "My uncle had one just like it."])
            + said(["Here you can see the switch at the back.", "Now we turn it on and-", "Now we turn it on and look at the light."], in: 1, from: 7)
        var decision = EditDecision()
        decision.keep = [2, 3, 4, 7, 9]
        decision.once = [.init(ids: [6], why: "a story about someone else.")]
        decision.unsure = [7]
        (decision.opening, decision.openings) = ([9], [3])
        change(&decision)
        let shoot = shoot([30, 20, 8], mute: [2]), review = EditReview(shoot, phrases: phrases, decided: decision, style: .tech)
        let job = AIEdit.Job(project: "Lamps", shoot: shoot, files: [], home: EditHome(library: URL(fileURLWithPath: "/nowhere/Library.fcpbundle"), event: "Event"), name: "Lamps – Edit Tech", options: EditOptions())
        let thought = AIEdit.Thought(shoot: shoot, heard: [:], phrases: phrases, decision: decision, mind: "Claude")
        return EditReviews.Cut(style: .tech, date: Date(), job: job, thought: thought, review: review, seconds: review.seconds, changes: nil)
    }

    static func review(_ change: (inout EditDecision) -> Void = { _ in }) -> EditReview { cut(change).review }

    static func told(_ items: [ReviewList.Item]) -> String {
        items.map { switch $0 { case .teaser: "T"; case .line(let row): "\(row)"; case .gap(let row): "(\(row))"; case .reason(let place): "?\(place)" } }.joined(separator: " ")
    }

    // MARK: What it lists

    static func lists() {
        var review = review(), list = ReviewList()
        // Rows: 0 the lamp with its try, 1, 2, 3 "Uh.", 4 the uncle, 5 the switch, 6 the light with its try, 7 the clip without sound.
        expect(review.rows.map(\.line.takes) == [[[1], [2]], [[3]], [[4]], [[5]], [[6]], [[7]], [[8], [9]], []], "the rows: \(review.rows.map(\.line.takes))")
        expect(told(list.items(review)) == "T 0 1 2 (3) 5 6 7", "the video: \(told(list.items(review)))")
        list.open = [3]
        expect(told(list.items(review)) == "T 0 1 2 (3) 3 4 5 6 7", "with what went: \(told(list.items(review)))")
        // What the editor takes out stays in its place. What comes back leaves the gap.
        review.set([1], isOn: false)
        review.set([4], isOn: true)
        list.open = []
        expect(told(list.items(review)) == "T 0 1 2 4 5 6 7", "after two changes, and a scrap alone is no row: \(told(list.items(review)))")
        list.view = .looks
        expect(told(list.items(review)) == "?0 4 ?1 5", "worth a look: \(told(list.items(review)))")
        list.view = .takes
        expect(told(list.items(review)) == "0", "said more than once, and well more than once: \(told(list.items(review)))")
        list.view = .all
        expect(told(list.items(review)) == "T 0 1 2 3 4 5 6 7", "everything: \(told(list.items(review)))")
        (list.view, list.search) = (.video, " LAMP ")
        expect(told(list.items(review)) == "0", "the lines with a word: \(told(list.items(review)))")
        list.search = "very first"
        expect(told(list.items(review)) == "0", "also in the take that was picked")
        list.search = "turn it on and-"
        expect(told(list.items(review)) == "6", "and in one that was not: \(told(list.items(review)))")
        list.search = "img_3"
        expect(told(list.items(review)) == "7", "a clip without words by its name: \(told(list.items(review)))")
        list.search = "nobody said this"
        expect(list.items(review).isEmpty, "nothing")
        let bare = Self.review { ($0.opening, $0.openings) = ([], []) }
        expect(!ReviewList().items(bare).contains(.teaser), "no teaser, and none to choose from")
        expect(ReviewList.count(.looks, review) == 2 && ReviewList.count(.takes, review) == 1 && ReviewList.count(.video, review) == 6 && ReviewList.count(.all, review) == 8, "the numbers on the views")
    }

    /// Lines that went in two clips are two gaps, and scraps alone are none.
    static func gaps() {
        let phrases = said(["One line that stays here.", "Uh.", "This one went for good.", "Um."]) + said(["And so did this one here.", "Er.", "Another line that stays here."], in: 1, from: 5)
        var decision = EditDecision()
        decision.keep = [1, 7]
        let review = EditReview(shoot([20, 20]), phrases: phrases, decided: decision, style: .tech)
        let items = ReviewList().items(review)
        guard items.count == 4, case .gap(let one) = items[1], case .gap(let other) = items[2] else { expect(false, "two gaps: \(told(items))"); return }
        var list = ReviewList()
        guard let first = list.gaps(review)[one], let second = list.gaps(review)[other] else { expect(false, "their lines"); return }
        expect(first.allSatisfy { review.rows[$0].recording == 0 } && second.allSatisfy { review.rows[$0].recording == 1 }, "each in its clip: \(first) \(second)")
        expect(Set(first).isDisjoint(with: second) && first.count + second.count + 2 == review.rows.count, "every row is in one place")
        let folded = ReviewList.folded(review, first)
        expect(folded.head.hasPrefix("cut · 1 line, 0:01") && folded.words == "“This one went for good.”" && folded.why.isEmpty, "in words: \(folded)")
        let story = Self.review()
        let named = ReviewList.folded(story, ReviewList().gaps(story)[3] ?? [])
        expect(named.words == "“My uncle had one just like it.”" && named.why == "a story about someone else.", "one that was named: \(named)")
        // A line in the middle of an open gap comes back: what is left on both sides stays open, scraps and all.
        var changed = review
        list.open = Set(first)
        changed.set([2], isOn: true)
        expect(told(list.items(changed)) == "0 (1) 1 2 (3) 3 (4) 6", "still open: \(told(list.items(changed)))")
        expect(ReviewList.folded(changed, [1]).head == "cut · 1 scrap", "nothing but scraps: \(ReviewList.folded(changed, [1]))")
        list.open = []
        expect(told(list.items(changed)) == "0 2 (3) 6", "and when it is closed they are not there: \(told(list.items(changed)))")
    }

    static func places() {
        var review = review { $0.careful = [.init(ids: [4], why: "")] }
        expect(review.places.map { ReviewList.reason($0, .tech) } == ["Stayed, and may say something private", "Went, though it was said only once: a story about someone else", "Stayed, and it was a close call"], "why: \(review.places.map { ReviewList.reason($0, .tech) })")
        expect(ReviewList.reason(review.places[1], .vlog) == "Went, and may be missed: a story about someone else", "out with friends that is nothing special")
        // Forwards over what is done, around the end. Backwards simply to the one before.
        func next(_ from: Int?, _ row: Int?, back: Bool = false, done: Set<Int> = []) -> Int? { ReviewList.place(review, after: from, row: row, backwards: back) { done.contains($0) } }
        expect(next(nil, nil) == 0 && next(0, 2) == 1 && next(2, 5) == 0 && next(nil, 3) == 1 && next(nil, 4) == 1 && next(nil, 6) == 0, "forwards, and around")
        expect(next(0, 2, done: [0, 1]) == 2 && next(1, 4, done: [1, 2]) == 0 && next(nil, 0, done: [0, 1, 2]) == nil, "to what nobody has looked at")
        expect(next(1, 4, back: true, done: [0, 1, 2]) == 0 && next(0, 2, back: true) == 2 && next(nil, 3, back: true) == 0 && next(nil, 6, back: true) == 2 && next(nil, nil, back: true) == 2, "and back")
        for place in review.places {
            let answers = ReviewList.answers(place)
            expect(answers.count == 2 && answers[0].rows.isEmpty && ReviewList.answer(review, place) == 0 && !ReviewList.isSettled(review, place), "the first one leaves it as it is")
            expect(answers[1].rows.allSatisfy { review.isOn($0) != answers[1].isOn }, "and the second one changes something")
            review.set(answers[1].rows, isOn: answers[1].isOn)
            expect(ReviewList.isSettled(review, place) && ReviewList.answer(review, place) == 1, "and then it is settled")
        }
        // Two lines that say the same, and a story of several.
        let twice = Self.review { _ in }, both = EditReview.Place(kind: .twice, rows: [1, 2])
        var one = twice
        one.set([2], isOn: false)
        expect(ReviewList.answers(both) == [.init(title: "Keep Both"), .init(title: "Take Out the First", rows: [1]), .init(title: "Take Out the Second", rows: [2])], "three answers: \(ReviewList.answers(both))")
        expect(ReviewList.answer(twice, both) == 0 && ReviewList.answer(one, both) == 2, "the one in force")
        one.set([1], isOn: false)
        expect(ReviewList.answer(one, both) == nil, "both are out, and no answer says that")
        expect(ReviewList.answers(.init(kind: .once(""), rows: [1, 2])).map(\.title) == ["Leave Them Out", "Put Them Back"], "several")
    }

    static func words() {
        var review = review()
        expect(ReviewList.takes(review, 0) == "take 2 of 2" && ReviewList.takes(review, 1).isEmpty && ReviewList.takes(review, 6).isEmpty, "a false start is no take: \(ReviewList.takes(review, 6))")
        review.choose(0, for: 0)
        expect(ReviewList.takes(review, 0) == "take 1 of 2", "the other one")
        expect(ReviewList.name(review, 7) == "“IMG_3”, a clip without sound", "a clip without sound: \(ReviewList.name(review, 7))")
        let quiet = EditReview(shoot([60, 12]), phrases: said(["One line that stays here."]), decided: { var it = EditDecision(); it.keep = [1]; return it }(), style: .tech)
        expect(quiet.rows.last.map { _ in ReviewList.name(quiet, quiet.rows.count - 1) } == "“IMG_2”, nobody speaks", "a clip without words")
    }

    // MARK: The window

    /// Keeps what the window saves.
    final class Shelf: @unchecked Sendable {
        private let lock = NSLock(), fails: Bool
        private var all = [(choices: EditReview.Choices, looked: Set<Int>)]()
        init(fails: Bool = false) { self.fails = fails }
        func put(_ review: EditReview, _ looked: Set<Int>) throws {
            if fails { throw CaptionError("the disk is full") }
            lock.withLock { all.append((review.choices, looked)) }
        }
        var last: (choices: EditReview.Choices, looked: Set<Int>)? { lock.withLock { all.last } }
        var count: Int { lock.withLock { all.count } }
    }

    @MainActor static func press(_ window: ReviewWindow, _ code: UInt16, _ letter: String = "", _ flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.window.windowNumber, context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) else { return }
        window.window.firstResponder?.keyDown(with: event)
    }
    static let (space, tab, left, right, down, up, enter, delete, escape): (UInt16, UInt16, UInt16, UInt16, UInt16, UInt16, UInt16, UInt16, UInt16) = (49, 48, 123, 124, 125, 126, 36, 51, 53)

    /// Every text there is to read in a window, but for the list.
    @MainActor static func text(_ window: ReviewWindow) -> [String] {
        func all(_ view: NSView) -> [String] { view is NSTableView || view.isHidden ? [] : ((view as? NSButton).map { [$0.title] } ?? (view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(all) }
        return all(window.window.contentView!).filter { !$0.isEmpty }
    }

    @MainActor static func open(_ cut: EditReviews.Cut, _ shelf: Shelf) -> ReviewWindow {
        let window = ReviewWindow(cut) { try shelf.put($0, $1) }
        window.missing = { _ in nil }
        window.window.makeFirstResponder(window.window.initialFirstResponder)
        return window
    }

    @MainActor static func window() throws {
        let shelf = Shelf(), window = open(cut(), shelf)
        expect(window.window.firstResponder is ReviewTable, "the list has the keyboard")
        expect(told(window.items) == "T 0 1 2 (3) 5 6 7" && window.current == .line(0), "it begins with the first line: \(told(window.items))")
        // V takes a line out and puts it back, and what was changed is on the shelf at once.
        press(window, 9, "v")
        expect(!window.review.isOn(0) && told(window.items) == "T 0 1 2 (3) 5 6 7" && window.current == .line(0), "out, and it stays where it was")
        expect(window.look(.line(0)).isStruck && window.look(.line(0)).isChanged && window.look(.line(0)).time == "–", "struck through: \(window.look(.line(0)))")
        press(window, 9, "V")
        expect(window.review.isOn(0) && window.review.changes == 0, "back in")
        // Arrows: lines up and down, takes left and right.
        press(window, right)
        expect(window.review.choices.takes[0] == 0 && window.look(.line(0)).note == "take 1 of 2", "the next take, around the end: \(window.look(.line(0)).note)")
        press(window, left)
        expect(window.review.choices.takes[0] == 1 && window.review.changes == 0, "and back")
        press(window, down); press(window, down); press(window, down)
        expect(window.current == .gap(3), "down to what went: \(String(describing: window.current))")
        press(window, right)
        expect(told(window.items) == "T 0 1 2 (3) 3 4 5 6 7", "opened: \(told(window.items))")
        press(window, left)
        expect(told(window.items) == "T 0 1 2 (3) 5 6 7", "and closed")
        // V on a gap puts back the line in it that was finished, not the scrap.
        press(window, 9, "v")
        expect(window.review.isOn(4) && !window.review.isOn(3), "the finished line is back: \(told(window.items))")
        expect(window.current == .line(4), "and is at hand: \(String(describing: window.current))")
        press(window, delete)
        expect(!window.review.isOn(4) && window.review.changes == 0, "Delete takes out as well")
        // Undo goes to what has changed.
        press(window, up); press(window, up); press(window, up); press(window, up); press(window, up)
        window.undoChange(nil)
        expect(window.review.isOn(4) && window.current == .line(4), "undone, and shown: \(String(describing: window.current))")
        window.undoChange(nil)
        expect(!window.review.isOn(4) && window.review.changes == 0, "undone again")
        window.redoChange(nil)
        expect(window.review.isOn(4), "and done again")
        window.startOver(nil)
        expect(window.review.changes == 0, "as it was picked")
        // The teaser: another line, the arrows, none.
        press(window, up); press(window, up); press(window, up)
        window.select(.line(1))
        press(window, 17, "t")
        expect(window.review.opening == [3] && window.current == .teaser, "a line of its own choice as the teaser: \(window.review.opening)")
        press(window, right)
        expect(window.review.opening == [9], "another one: \(window.review.opening)")
        press(window, 9, "v")
        expect(window.review.opening.isEmpty && !window.look(.teaser).isOn && window.look(.teaser).note == "2 to choose from", "no teaser: \(window.look(.teaser))")
        press(window, 9, "v")
        expect(window.review.opening == [9], "and the first one again")
        // Return never makes the project.
        var end: ReviewWindow.End?
        window.ended = { end = $0 }
        window.select(.line(1))
        press(window, enter)
        expect(end == nil && text(window).contains("⌘↩ makes the project."), "Return alone says what does")
        // Delete only takes out.
        press(window, delete)
        press(window, delete)
        expect(!window.review.isOn(1) && text(window).contains("That is not in the video. V puts it back."), "Delete twice")
        press(window, 9, "v")
        expect(window.review.isOn(1), "V puts it back")
        // Keys with ⌘ are the menu's, and letters without a meaning are nobody's.
        press(window, 9, "v", .command)
        press(window, 12, "q")
        expect(window.review.isOn(1), "⌘V is not V")
        window.leave(.later)
        expect(end == .later && shelf.last?.choices == window.review.choices, "everything is kept as the window goes")
    }

    @MainActor static func buttons() throws {
        let shelf = Shelf(), window = open(cut { $0.careful = [.init(ids: [4], why: "a name")] }, shelf)
        func button(_ title: String, in view: NSView? = nil) -> NSButton? {
            let view = view ?? window.window.contentView!
            for own in view.subviews { if let found = own as? NSButton, found.title == title { return found }; if let found = button(title, in: own) { return found } }
            return nil
        }
        // Tab goes from place to place, also into a gap that is closed.
        press(window, tab)
        expect(window.current == .line(2) && button("Keep It") != nil && window.looked.isEmpty, "the first place: \(String(describing: window.current))")
        button("Keep It")?.performClick(nil)
        expect(window.looked == [0] && window.review.changes == 0 && window.current == .line(4), "kept, and the next one: \(window.looked) \(String(describing: window.current))")
        expect(told(window.items).contains("(3) 3 4"), "its gap is open: \(told(window.items))")
        button("Put It Back")?.performClick(nil)
        expect(window.review.isOn(4) && window.looked == [0, 1] && window.current == .line(5) && text(window).contains("Back in: “My uncle had one just like it.”   ⌘Z"), "back in, and the next one: \(String(describing: window.current)) \(text(window))")
        expect(text(window).contains("Show Me"), "one is left")
        button("Take It Out")?.performClick(nil)
        expect(!window.review.isOn(5) && window.looked == [0, 1, 2] && !text(window).contains("Show Me"), "out, and that was the last one: \(text(window))")
        // Whoever comes back sees what became of a place, and can still say otherwise.
        window.select(.line(4))
        expect(button("Put It Back")?.image != nil && button("Leave It Out")?.image == nil, "the answer that was given has a mark")
        button("Leave It Out")?.performClick(nil)
        expect(!window.review.isOn(4) && window.review.changes == 1, "changed back")
        press(window, tab, "", .shift)
        expect(window.current == .line(2), "back to the one before: \(String(describing: window.current))")
        press(window, tab)
        expect(window.current == .line(2) && text(window).contains { $0.hasPrefix("That was the last one.") }, "and nothing is left to go to: \(text(window))")
        // Leaving a place with Tab says that it is all right as it is.
        let next = open(cut(), shelf)
        press(next, tab)
        expect(next.current == .line(4) && next.looked.isEmpty, "at the first one: \(String(describing: next.current))")
        press(next, tab)
        expect(next.current == .line(5) && next.looked == [0] && shelf.last?.looked == [0], "and that is kept: \(next.looked)")
        press(next, enter)
        expect(next.looked == [0, 1] && next.review.changes == 0, "Return says the same")
        next.leave(.later)
        // The views, and where the row at hand is in them.
        window.show(.looks)
        expect(told(window.items) == "?0 2 ?1 4 ?2 5", "worth a look: \(told(window.items))")
        press(window, down); press(window, down); press(window, down)
        expect(window.current == .line(5), "over the headings: \(String(describing: window.current))")
        window.show(.takes)
        expect(told(window.items) == "0" && window.current == .line(0), "said more than once: \(told(window.items))")
        window.show(.video)
        expect(window.current == .line(0), "back to the video")
        // A phrase out of a longer line.
        let long = said(["Now the screen of this phone is", "bigger than", "the one before it."], pause: 0.5)
        var decision = EditDecision()
        decision.keep = [1, 2, 3]
        let shoot = shoot([60]), one = EditReview(shoot, phrases: long, decided: decision, style: .tech)
        var other = cut()
        (other.review, other.thought.shoot, other.thought.phrases, other.thought.decision, other.seconds) = (one, shoot, long, decision, one.seconds)
        let parts = ReviewWindow(other) { _, _ in }
        expect(one.rows.first?.line.takes == [[1, 2, 3]], "a sentence with two pauses is one row: \(one.rows.map(\.line.takes))")
        func box(_ title: String, in view: NSView) -> NSButton? { for own in view.subviews { if let found = own as? NSButton, found.title == title { return found }; if let found = box(title, in: own) { return found } }; return nil }
        box("bigger than", in: parts.window.contentView!)?.performClick(nil)
        expect(!parts.review.isIn(2) && parts.review.isIn(1) && parts.look(.line(0)).words == "Now the screen of this phone is the one before it.", "one part of it is out: \(parts.look(.line(0)).words)")
        window.leave(.later)
        parts.leave(.later)
        // Every size it can have, and nothing at all in it.
        for size in [NSSize(width: 900, height: 560), NSSize(width: 2400, height: 1300)] {
            let window = ReviewWindow(cut(), size: size) { _, _ in }
            window.window.contentView?.layoutSubtreeIfNeeded()
            for view in window.window.contentView!.subviews where !view.isHidden { expect(window.window.contentView!.bounds.insetBy(dx: -1, dy: -1).contains(view.frame), "inside the window: \(type(of: view)) \(view.frame) in \(size)") }
            window.leave(.later)
        }
    }

    /// Nothing that was changed is lost on the way out.
    @MainActor static func leaving() async throws {
        let shelf = Shelf(), window = open(cut(), shelf)
        var ends = [ReviewWindow.End]()
        window.ended = { ends.append($0) }
        func wait(_ condition: () -> Bool) async throws { for _ in 0..<200 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) } }
        for _ in 0..<5 { press(window, 9, "v"); press(window, down) }
        // The drive is not there: the window stays, and the picks with it.
        window.missing = { _ in .footage }
        window.makeProject(nil)
        try await wait { text(window).contains { $0.hasPrefix("Connect the drive") } }
        expect(ends.isEmpty && text(window).contains { $0.hasPrefix("Connect the drive with the footage first.") }, "not without the footage: \(text(window))")
        window.missing = { _ in nil }
        window.makeProject(nil)
        window.makeProject(nil)
        try await wait { !ends.isEmpty }
        expect(ends == [.make] && shelf.last?.choices == window.review.choices && shelf.count >= 5, "the project is made of what is on the shelf: \(ends)")
        window.leave(.later)
        expect(ends == [.make], "it ends once")
        // With a full disk no project is made: it would be another one than the editor has seen. Closing it says so once.
        let full = Shelf(fails: true), stuck = open(cut(), full)
        ends = []
        stuck.ended = { ends.append($0) }
        press(stuck, 9, "v")
        stuck.makeProject(nil)
        try await wait { text(stuck).contains { $0.contains("no project was made") } }
        expect(ends.isEmpty, "not with changes that could not be saved: \(text(stuck))")
        stuck.leaveForLater(nil)
        expect(ends.isEmpty && text(stuck).contains { $0.contains("Press Later again to close anyway.") }, "once it says so: \(text(stuck))")
        stuck.leaveForLater(nil)
        expect(ends == [.later], "but it can be closed")
        // The helper is gone, or the Mac is being shut down: there is nobody to ask.
        let last = open(cut(), full)
        ends = []
        last.ended = { ends.append($0) }
        last.leave(.later, isForced: true)
        expect(ends == [.later], "closed in any case")
        // Nothing is in the video.
        let empty = open(cut { ($0.keep, $0.opening, $0.openings, $0.unsure) = ([], [], [], []) }, shelf)
        empty.review.rows.indices.filter { empty.review.isOn($0) }.forEach { empty.select(.line($0)); press(empty, delete) }
        ends = []
        empty.ended = { ends.append($0) }
        empty.makeProject(nil)
        expect(empty.run.seconds == 0 && ends.isEmpty && text(empty).contains("There is nothing in the video."), "no project of nothing: \(empty.run.seconds)")
        empty.leave(.later)
        // The way through the files.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try EditReviews().save(window.review, looked: [1], in: folder)
        let kept = try JSONDecoder().decode(EditReviews.Changes.self, from: Data(contentsOf: folder.appendingPathComponent("changes.json")))
        expect(kept.choices == window.review.choices && kept.looked == [1] && kept.count == window.review.changes, "kept with the places that were looked at")
    }

    // MARK: The film

    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("films-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    /// A film whose frames carry their numbers, black for 0 and white for 1, the highest place on the left. `clip` is added a thousand
    /// times. The sound is steady for a second at a time: a hundredth for the first, two for the second.
    static func film(_ name: String, _ size: CGSize, frames: Int, clip: Int, turn: CGAffineTransform = .identity) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name), writer = try AVAssetWriter(outputURL: url, fileType: .mov), width = Int(size.width), height = Int(size.height)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        picture.transform = turn
        picture.mediaTimeScale = 600
        let into = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        writer.add(picture)
        writer.add(sound)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: true)!
        // Each has a turn of its own whenever there is room for it. One after the other, the writer waited for the one while this waited
        // for the other.
        func feed(_ input: AVAssetWriterInput, _ count: Int, _ next: @escaping (Int) -> Bool) async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                var at = 0
                input.requestMediaDataWhenReady(on: DispatchQueue(label: "film")) {
                    while input.isReadyForMoreMediaData {
                        guard at < count, next(at) else { input.markAsFinished(); done.resume(); return }
                        at += 1
                    }
                }
            }
        }
        async let seen: Void = feed(picture, frames) { frame in
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, into.pixelBufferPool!, &buffer)
            guard let buffer else { return false }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self), row = CVPixelBufferGetBytesPerRow(buffer) / 4, number = clip * 1000 + frame
            for x in 0..<width { let isLight = number >> (12 - x * 13 / width) & 1 == 1; for y in 0..<height { base[y * row + x] = isLight ? 0xFFFF_FFFF : 0xFF00_0000 } }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            return into.append(buffer, withPresentationTime: CMTime(value: Int64(frame) * 20, timescale: 600))
        }
        // A thirtieth of a second of sound for each.
        async let heard: Void = feed(sound, frames) { frame in
            let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            samples.frameLength = 1600
            for sample in 0..<1600 { samples.floatChannelData![0][sample] = Float(frame / 30 + 1) / 100 }
            guard let buffer = try? sampleBuffer(samples, at: CMTime(value: Int64(frame) * 1600, timescale: 48000)) else { return false }
            return sound.append(buffer)
        }
        _ = await (seen, heard)
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CaptionError("no film") }
        return url
    }

    static func sampleBuffer(_ samples: AVAudioPCMBuffer, at time: CMTime) throws -> CMSampleBuffer {
        var out: CMSampleBuffer?, timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: samples.format.formatDescription, sampleCount: Int(samples.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &out)
        guard let out, CMSampleBufferSetDataBufferFromAudioBufferList(out, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: samples.audioBufferList) == noErr else { throw CaptionError("no sound") }
        return out
    }

    /// The number a picture carries. `box` is where in it the bars are, nil for all of it.
    static func number(_ image: CGImage, in box: CGRect? = nil) -> Int {
        let box = box ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (0..<13).reduce(0) { sum, place in sum << 1 | (pixels[Int(box.midY) * image.width + Int(box.minX + (Double(place) + 0.5) * box.width / 13)] > 128 ? 1 : 0) }
    }

    /// The frames of a film as they come, by the number each carries.
    static func frames(_ film: ReviewFilm, at seconds: [Double], in box: CGRect? = nil) async throws -> [Int] {
        let generator = AVAssetImageGenerator(asset: film.composition)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter, generator.appliesPreferredTrackTransform) = (.zero, .zero, true)
        generator.videoComposition = film.pictures
        var out = [Int]()
        for second in seconds { out.append(number(try await generator.image(at: CMTime(seconds: second, preferredTimescale: 6000)).image, in: box)) }
        return out
    }

    /// How loud the film is at some moments, before and after its volumes.
    static func levels(_ film: ReviewFilm, at seconds: [Double], mixed: Bool) async throws -> [Float] {
        let reader = try AVAssetReader(asset: film.composition), tracks = try await film.composition.loadTracks(withMediaType: .audio)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        if mixed { output.audioMix = film.sounds }
        reader.add(output)
        reader.startReading()
        var samples = [Float]()
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var data = Data(count: CMBlockBufferGetDataLength(block))
            data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            data.withUnsafeBytes { samples += $0.bindMemory(to: Float.self) }
        }
        return seconds.map { let at = Int($0 * 48000); return samples.indices.contains(at) ? samples[at] : -1 }
    }

    static func films() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = try await film("one.mov", CGSize(width: 416, height: 240), frames: 300, clip: 1), other = try await film("other.mov", CGSize(width: 416, height: 240), frames: 240, clip: 2)
        // The files begin at a timecode of their own, half a frame off the project's.
        var shoot = shoot([10, 8, 5], start: RationalTime(108_010, 30))
        shoot.recordings[1].asset.start = RationalTime(7201, 60)
        guard let first = await ReviewFilm.Source.open(one), let second = await ReviewFilm.Source.open(other) else { expect(false, "the films open"); return }
        expect(first.picture != nil && first.sounds.count == 1 && first.look.size == CGSize(width: 416, height: 240), "what is in a film: \(first.look)")
        let nothing = await ReviewFilm.Source.open(folder.appendingPathComponent("not there.mov"))
        expect(nothing == nil, "one that is not there")
        let pieces = [EditPiece(recording: 0, first: 60, end: 90, isOn: true, phrases: [1]), EditPiece(recording: 1, first: 30, end: 45, isOn: true, phrases: [2]), EditPiece(recording: 0, first: 100, end: 160, isOn: false, phrases: [3]),
                      EditPiece(recording: 2, first: 0, end: 30, isOn: true, phrases: []), EditPiece(recording: 0, first: 200, end: 230, isOn: true, phrases: [4])]
        let film = ReviewFilm.make(pieces, shoot, sources: [0: first, 1: second])
        expect(film.seconds == 3.5 && film.hasPicture && film.pictures == nil && film.sounds == nil, "\(film.seconds) seconds, and no composer for films of one kind")
        let length = try await film.composition.load(.duration)
        expect(abs(length.seconds - 3.5) < 0.001, "as long as its pieces: \(length.seconds)")
        // The first and the last frame of each piece, and one in the middle. The second file begins half a frame late, and its frame may be
        // the one before.
        let seen = try await frames(film, at: [0.01, 0.5, 0.98, 1.01, 1.48, 2.51, 3.48])
        expect([1060, 1075, 1089].elementsEqual(seen[0...2]) && [1200, 1229].elementsEqual(seen[5...6]), "each frame is the right one: \(seen)")
        expect(abs(seen[3] - 2030) <= 1 && abs(seen[4] - 2044) <= 1, "and in the second file: \(seen[3...4])")
        // The sound is from the same moments. What is not there is silent.
        let loud = try await levels(film, at: [0.5, 1.25, 2, 3], mixed: false)
        expect(abs(loud[0] - 0.03) < 0.001 && abs(loud[1] - 0.02) < 0.001 && loud[2] == 0 && abs(loud[3] - 0.08) < 0.001, "its sound: \(loud)")
        // One clip was said quietly, and is as loud as the other here.
        let quiet = EditSound(levels: [Float](repeating: -40, count: 1000)), normal = EditSound(levels: [Float](repeating: -18, count: 800))
        let even = ReviewFilm.make(pieces, shoot, sources: [0: first, 1: second], heard: [0: quiet, 1: normal]), louder = try await levels(even, at: [0.01, 0.5, 0.99, 1.01, 1.25, 1.49, 3], mixed: true)
        expect(abs(louder[1] - 0.03 * pow(10, 0.9)) < 0.01 && abs(louder[4] - 0.02) < 0.001 && abs(louder[6] - 0.08 * pow(10, 0.9)) < 0.02, "a quiet voice is played louder: \(louder)")
        expect(abs(louder[0] - louder[2]) < 0.005 && abs(louder[3] - louder[5]) < 0.002, "and steadily: \(louder)")
        expect(ReviewFilm.gain(EditPiece(recording: 0, first: 0, end: 60, isOn: true, phrases: []), shoot, quiet) == 1, "but not a shot without words")
        // Beyond the end of a file there is nothing, and what comes after it stays in its place.
        let over = ReviewFilm.make([EditPiece(recording: 1, first: 230, end: 260, isOn: true, phrases: []), EditPiece(recording: 0, first: 10, end: 20, isOn: true, phrases: [])], shoot, sources: [0: first, 1: second])
        let after = try await frames(over, at: [1.05])
        expect(after == [1011], "after the end of a file: \(after)")
        expect(ReviewFilm.make([], shoot, sources: [:]).seconds == 0, "nothing at all")
    }

    /// Upright, level and upside down in one cut.
    static func turned() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let level = try await film("level.mov", CGSize(width: 416, height: 240), frames: 60, clip: 1), upright = try await film("upright.mov", CGSize(width: 416, height: 240), frames: 60, clip: 2, turn: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0))
        let over = try await film("over.mov", CGSize(width: 416, height: 240), frames: 60, clip: 3, turn: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 416, ty: 240))
        var sources = [Int: ReviewFilm.Source]()
        for (index, file) in [level, upright, over].enumerated() { sources[index] = await ReviewFilm.Source.open(file) }
        expect(sources[1]?.look.size == CGSize(width: 240, height: 416), "a phone held upright: \(String(describing: sources[1]?.look.size))")
        let shoot = shoot([2, 2, 2])
        func piece(_ index: Int) -> EditPiece { EditPiece(recording: index, first: 10, end: 40, isOn: true, phrases: []) }
        // Alone, each needs nobody to turn it.
        let alone = ReviewFilm.make([piece(1)], shoot, sources: sources)
        let tall = try await AVAssetImageGenerator(asset: alone.composition).image(at: .zero).image
        expect(alone.pictures == nil && alone.composition.tracks(withMediaType: .video).first?.preferredTransform.b == 1, "one kind alone: \(tall.width) by \(tall.height)")
        let film = ReviewFilm.make([piece(0), piece(1), piece(2)], shoot, sources: sources)
        guard let composer = film.pictures else { expect(false, "several kinds need a composer"); return }
        expect(composer.renderSize == CGSize(width: 1920, height: 1080) && composer.instructions.count == 3, "in the project's frame: \(composer.renderSize)")
        // The level one fills the height. 416 by 240 in 1920 by 1080 is 1872 wide.
        let box = CGRect(x: 24, y: 0, width: 1872, height: 1080)
        let first = try await frames(film, at: [0.01, 0.98], in: box)
        expect(first == [1010, 1039], "the level one: \(first)")
        let generator = AVAssetImageGenerator(asset: film.composition)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        generator.videoComposition = composer
        // Turned by half, its bars run from right to left.
        let third = try await generator.image(at: CMTime(value: 201, timescale: 100)).image
        let turned = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        turned.translateBy(x: 1920, y: 1080)
        turned.rotate(by: .pi)
        turned.draw(third, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        expect(number(turned.makeImage()!, in: box) == 3010, "the one upside down is turned: \(number(turned.makeImage()!, in: box))")
        // The upright one is in the middle, with black on both sides.
        let second = try await generator.image(at: CMTime(value: 101, timescale: 100)).image
        let narrow = CGContext(data: nil, width: 1080, height: 1920, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Back onto its side: a quarter turn against the clock.
        narrow.translateBy(x: 1080, y: 0)
        narrow.rotate(by: .pi / 2)
        narrow.draw(second, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let wide = 1080.0 * 240 / 416, upper = CGRect(x: 0, y: (1920 - wide) / 2, width: 1080, height: wide)
        expect(number(narrow.makeImage()!, in: upper) == 2010, "the upright one stands: \(number(narrow.makeImage()!, in: upper))")
    }
}
