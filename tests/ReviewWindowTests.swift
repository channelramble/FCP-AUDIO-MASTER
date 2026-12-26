import AppKit
import AVFoundation
import os

/// Checks for the window in which a cut is looked over before it becomes a project: what it lists, what its keys and buttons do, and
/// the film it plays. Nothing is shown and nothing is heard.
///
/// The films are made here: every frame carries its own number as black and white bars, and the sound says by its level which second it
/// is. So it can be read off a cut whether each frame of it is the right one.
/// Run: tests/run.zsh look
/// With WALK=<any number> it also presses keys by chance for some minutes while films play (`walkPlaying`).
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
        outputDuration()
        try buttons()
        try meant()
        try ticked()
        try firstTime()
        fromProject()
        try hands()
        walk()
        sizes()
        try await leaving()
        try await playing()
        if ProcessInfo.processInfo.environment["WALK"] != nil { try await walkPlaying() }
        try await films()
        try await turned()
        try await placed()
        print(failures == 0 ? "All checks of the review window passed." : "\(failures) checks FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: A cut

    static func shoot(_ seconds: [Double], mute: Set<Int> = [], start: RationalTime = RationalTime(0, 1)) -> EditShoot {
        var shoot = EditShoot(frame: RationalTime(100, 3000), width: 1920, height: 1080)
        for (index, length) in seconds.enumerated() {
            let asset = EditAsset(identifier: "file-\(index)", name: "IMG_\(index + 1)", start: start, length: RationalTime(Int64(length * 30), 30), hasAudio: !mute.contains(index))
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
        list.search = "without sound"
        expect(list.items(review).isEmpty, "what the list says in place of words was said by nobody")
        // A shot in which nobody speaks, and a whole clip of that.
        let quiet = EditReview(shoot([60, 12]), phrases: said(["One line that stays here.", "And nobody is here."]), decided: { var it = EditDecision(); it.keep = [1, 2]; return it }(), style: .tech)
        for (text, rows) in [("nobody", "1"), ("here", "0 1"), ("speaks", ""), ("img_2", "3")] {
            list.search = text
            expect(quiet.rows.count == 4 && told(list.items(quiet)) == rows, "“\(text)” is in \(told(list.items(quiet))) of \(quiet.rows.map(\.kind))")
        }
        // Nobody types the comma, nor the bent apostrophe.
        let spoken = EditReview(shoot([30]), phrases: said(["Okay, so this phone came out in 2011.", "Yeah, it doesn’t have a case."]), decided: { var it = EditDecision(); it.keep = [1, 2]; return it }(), style: .tech)
        for (text, rows) in [("okay so this phone", "0"), ("yeah it doesn't", "1"), ("Okay, so", "0"), ("so, this", "0"), ("2011", "0"), ("okay it", ""), (",", "0 1"), ("?", "")] {
            list.search = text
            expect(told(list.items(spoken)) == rows, "“\(text)” is in \(told(list.items(spoken)))")
        }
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
        // Something that went was at least a second long, whatever the clock says. And a clip in which nobody speaks is no line.
        var quick = said(["One line that stays here.", "This one went for good."])
        quick[1].stretch.end = quick[1].stretch.start + 0.8
        let short = EditReview(shoot([5, 30]), phrases: quick, decided: { var it = EditDecision(); it.keep = [1]; return it }(), style: .tech), gone = ReviewList().gaps(short)
        expect(gone.sorted { $0.key < $1.key }.map { ReviewList.folded(short, $0.value).head } == ["cut · 1 line, 0:01", "cut · 1 shot, 0:30"], "a quick line, and a shot: \(gone.values.map { ReviewList.folded(short, $0).head })")
        expect(gone.sorted { $0.key < $1.key }.map { ReviewList.counted(short, $0.value) } == ["1 line", "1 shot"] && ReviewList.counted(review, review.rows.indices.filter { !review.isOn($0) }) == "2 lines", "how many: \(gone.values.map { ReviewList.counted(short, $0) })")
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
        expect(review.places.map { ReviewList.reason(review, $0) } == ["Stayed, and may say something private", "Went, though it was said only once: a story about someone else", "Stayed, and it was a close call"], "why: \(review.places.map { ReviewList.reason(review, $0) })")
        let friends = EditReview(review.shoot, phrases: review.phrases, decided: Self.cut().thought.decision, style: .vlog)
        expect(friends.places.first.map { ReviewList.reason(friends, $0) } == "Went, and may be missed: a story about someone else", "out with friends that is nothing special: \(friends.places)")
        // Nor is it said above a list of its takes.
        expect(ReviewList.reason(review, .init(kind: .once("the lamp."), rows: [0])) == "Went, and may be missed: the lamp", "a line that has two takes")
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
        // With another take a line is in the video as before, and the answer that keeps it is the one in force.
        var other = Self.review { ($0.unsure, $0.once) = ([2], []) }
        other.choose(0, for: 0)
        expect(ReviewList.isSettled(other, other.places[0]) && ReviewList.answer(other, other.places[0]) == 0, "kept, with another take: \(String(describing: ReviewList.answer(other, other.places[0])))")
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
        // One that could not be listened to has its sound in the video, and nobody should think that it has none.
        var deaf = shoot([60, 12], mute: [1])
        deaf.recordings[1].asset.hasAudio = true
        func name(_ shoot: EditShoot) -> String { ReviewList.name(EditReview(shoot, phrases: said(["One line that stays here."]), decided: { var it = EditDecision(); it.keep = [1]; return it }(), style: .tech), 2) }
        expect(name(deaf) == "“IMG_2”, nothing was heard in it", "one that could not be listened to: \(name(deaf))")
        deaf.recordings[1].settings = [(0, EditSetting(role: "dialogue", volume: EditSetting.silence))]
        expect(name(deaf) == "“IMG_2”, a clip without sound", "one that is turned all the way down: \(name(deaf))")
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

    @MainActor static func press(_ window: ReviewWindow, _ code: UInt16, _ letter: String = "", _ flags: NSEvent.ModifierFlags = [], isHeld: Bool = false) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.window.windowNumber, context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: isHeld, keyCode: code) else { return }
        window.window.firstResponder?.keyDown(with: event)
    }

    /// The first view of a kind, among those that `fits` takes.
    @MainActor static func find<View: NSView>(_ kind: View.Type, in view: NSView, _ fits: (View) -> Bool = { _ in true }) -> View? {
        for own in view.subviews { if let found = own as? View, fits(found) { return found }; if let found = find(kind, in: own, fits) { return found } }
        return nil
    }
    static let (space, tab, left, right, down, up, enter, delete, escape): (UInt16, UInt16, UInt16, UInt16, UInt16, UInt16, UInt16, UInt16, UInt16) = (49, 48, 123, 124, 125, 126, 36, 51, 53)

    /// Every text there is to read in a window, but for the list.
    @MainActor static func text(_ window: ReviewWindow) -> [String] {
        func all(_ view: NSView) -> [String] { view is NSTableView || view.isHidden ? [] : ((view as? NSButton).map { [$0.title] } ?? (view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(all) }
        return all(window.window.contentView!).filter { !$0.isEmpty }
    }

    @MainActor static func open(_ cut: EditReviews.Cut, _ shelf: Shelf = Shelf()) -> ReviewWindow {
        let window = ReviewWindow(cut) { try shelf.put($0, $1) }
        window.missing = { _, _ in nil }
        window.window.makeFirstResponder(window.window.initialFirstResponder)
        return window
    }

    @MainActor static func outputDuration() {
        for enabled in [false, true] {
            var original = cut()
            original.job.options.leaveCuts = enabled
            let window = open(original)
            defer { window.leave(.later) }
            window.window.setContentSize(NSSize(width: 900, height: 560))
            let content = window.window.contentView!
            guard let toggle = find(NSButton.self, in: content, { $0.title == "Keep disabled clips" }),
                  let views = find(NSSegmentedControl.self, in: content) else {
                expect(false, "missing project layout choice")
                continue
            }
            let preview = window.run.seconds
            expect(window.includesDisabledClips == enabled, "starts with the option from the edit window")
            func checkHeader() {
                content.layoutSubtreeIfNeeded()
                let frames = window.review.pieces(leaveCuts: true).reduce(0) { $0 + $1.frames }
                let label = "Timeline " + ReviewList.clock(Double(frames) / window.review.shoot.fps)
                expect(text(window).contains(label) == window.includesDisabledClips, "actual timeline duration when disabled clips are on: \(text(window))")
                expect(toggle.frame.maxX < views.frame.minX && toggle.frame.width >= toggle.intrinsicContentSize.width - 1, "room at the minimum width: \(toggle.frame) and \(views.frame)")
            }
            checkHeader()
            toggle.performClick(nil)
            expect(window.includesDisabledClips != enabled && window.run.seconds == preview && window.review.changes == 0, "the output choice does not change picks or playback")
            checkHeader()
            if !window.includesDisabledClips { toggle.performClick(nil) }
            window.select(.line(1))
            press(window, 9, "v")
            checkHeader()
        }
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
        expect(window.review.opening == [3] && window.current == .line(1) && text(window).contains("The video opens with “It costs forty dollars in the store.”   ⌘Z"), "a line of its own choice as the teaser, and the list stays: \(window.review.opening) \(text(window))")
        window.select(.teaser)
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
        // The menus reach the window also while another program is in front, where no window has the keyboard.
        let bar = ReviewApp.menu(window), named = bar.items.compactMap(\.submenu).flatMap(\.items).filter { !$0.isSeparatorItem }
        for item in named where item.submenu == nil { expect(item.target === window || [NSApplication.self, NSText.self, NSWindow.self].contains { (type: AnyClass) in type.instancesRespond(to: item.action) }, "“\(item.title)” is for somebody") }
        window.select(.line(1))
        if let line = bar.items.compactMap(\.submenu).first(where: { $0.title == "Line" }) { line.performActionForItem(at: 0); expect(!window.review.isOn(1), "out by the menu"); line.performActionForItem(at: 0) }
        expect(window.review.isOn(1) && named.filter { $0.target === window }.count >= 16, "and back: \(named.filter { $0.target === window }.count)")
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

    /// The keys go for what is meant, and nothing that somebody has taken out comes back without a word.
    @MainActor static func meant() throws {
        let shelf = Shelf()
        func said(_ window: ReviewWindow, _ words: String) -> Bool { text(window).contains(words) }
        // A passage with a gap in it: V takes out its lines and leaves the gap alone, and says how many lines it was.
        var window = open(cut(), shelf)
        window.select(.line(1))
        for item in [ReviewList.Item.line(2), .gap(3), .line(5)] { window.select(item, extending: true) }
        press(window, 9, "v")
        expect(window.review.choices.on == [true, false, false, false, false, false, true, true] && said(window, "Out: 3 lines   ⌘Z"), "a passage: \(window.review.choices.on) \(text(window))")
        press(window, 9, "v")
        expect(window.review.changes == 0 && said(window, "Back in: 3 lines   ⌘Z"), "and back: \(window.review.choices.on)")
        window.select(.line(2))
        press(window, 9, "v")
        window.select(.line(1), extending: true)
        press(window, 9, "v")
        expect(window.review.changes == 0 && said(window, "Back in: “And it is made of brass.”   ⌘Z"), "only what changes is named: \(text(window))")
        // A gap alone is what is meant by V on it.
        window.select(.gap(3))
        press(window, 9, "v")
        expect(window.review.isOn(4) && window.review.changes == 1, "a gap")
        window.undoChange(nil)

        // An arrow on a line that is out puts it back, with the other take. That is said.
        window.select(.line(0))
        press(window, 9, "v")
        press(window, right)
        expect(window.review.isOn(0) && window.review.choices.takes[0] == 0 && said(window, "Back in: “This is the first lamp I ever bought.”   ⌘Z"), "an arrow on a line that is out: \(text(window))")
        window.undoChange(nil); window.undoChange(nil)
        expect(window.review.changes == 0, "as it was")

        // The teaser goes with its line, and both are named.
        window.select(.line(6))
        press(window, 9, "v")
        expect(window.review.opening.isEmpty && said(window, "Out: “Now we turn it on and look at the light.”, and the teaser with it   ⌘Z"), "with its line: \(text(window))")
        expect(!window.look(.teaser).isOn && window.look(.teaser).isChanged, "the teaser's box: \(window.look(.teaser))")
        // V on the teaser then takes one whose line is there. The other line stays out.
        window.select(.teaser)
        press(window, 9, "v")
        expect(window.review.opening == [3] && !window.review.isOn(6), "another teaser: \(window.review.opening)")
        press(window, right)
        expect(window.review.opening == [3] && !window.review.isOn(6), "the arrows step over it: \(window.review.opening)")
        window.select(.line(1))
        press(window, 9, "v")
        window.select(.teaser)
        press(window, right)
        expect(!window.review.isOn(6) && !window.review.isOn(1) && said(window, "The lines of these teasers are not in the video. A click on one brings its line back."), "none of them is there: \(text(window))")
        // A click on a card is a clear word.
        func card(_ text: String, in view: NSView) -> ReviewCard? { for own in view.subviews { if let found = own as? ReviewCard, found.accessibilityLabel()?.contains(text) == true { return found }; if let found = card(text, in: own) { return found } }; return nil }
        _ = card("look at the light", in: window.window.contentView!)?.accessibilityPerformPress()
        expect(window.review.opening == [9] && window.review.isOn(6) && !window.review.isOn(1) && said(window, "Back in for the teaser: “Now we turn it on and look at the light.”   ⌘Z"), "a card: \(text(window))")
        expect(card("look at the light", in: window.window.contentView!)?.acceptsFirstMouse(for: nil) == false, "a click that brings the window to the front chooses nothing")
        window.leave(.later)

        // A teaser of one's own comes back with V, and the arrows still find it after another one was tried.
        window = open(cut(), shelf)
        window.select(.line(0))
        press(window, 17, "t")
        expect(window.current == .line(0) && window.review.opening == [2] && window.look(.teaser).note == "3 of 3", "one's own: \(window.look(.teaser))")
        window.select(.teaser)
        press(window, 9, "v")
        expect(window.review.opening.isEmpty, "none")
        press(window, 9, "v")
        expect(window.review.opening == [2], "the same one again: \(window.review.opening)")
        press(window, right)
        expect(window.review.opening == [9], "the first one: \(window.review.opening)")
        press(window, left)
        expect(window.review.opening == [2], "and back: \(window.review.opening)")
        // Other pauses are everywhere. Taking them back leaves everybody where they are, and taking a teaser back shows it.
        let pauses = find(NSPopUpButton.self, in: window.window.contentView!) { $0.accessibilityLabel() == "Pauses" }!
        window.select(.line(5))
        pauses.selectItem(at: 0)
        _ = pauses.sendAction(pauses.action, to: pauses.target)
        expect(window.review.choices.pauses == .short, "shorter pauses")
        window.undoChange(nil)
        expect(window.review.choices.pauses == .usual && window.current == .line(5), "still at the same line: \(String(describing: window.current))")
        window.redoChange(nil)
        expect(window.review.choices.pauses == .short && window.current == .line(5), "and forwards: \(String(describing: window.current))")
        window.undoChange(nil); window.undoChange(nil)
        expect(window.review.opening == [9] && window.current == .line(5) && said(window, "The video opens with “Now we turn it on and look at the light.”"), "the teaser: \(String(describing: window.current)) \(text(window))")
        window.leave(.later)

        // One that is too long is none, and nothing else happens.
        window = open(cut { _ in }.with(Self.said([String(repeating: "word after ", count: 25) + "word.", "And the battery is fine."]), keep: [1, 2]), shelf)
        press(window, 17, "t")
        expect(window.review.changes == 0 && window.current == .line(0) && said(window, "A teaser is a glimpse of 12 seconds at most. This is longer."), "too long: \(text(window))")
        window.leave(.later)

        // A line that was put back and is taken out again stays where it is, as every line does that somebody takes out. V and V again are for it.
        window = open(cut { $0.keep = [2, 7, 9] }, shelf)
        window.select(.gap(1))
        press(window, right)
        window.select(.line(4))
        press(window, 9, "v")
        window.select(.gap(1))
        press(window, left)
        expect(told(window.items) == "T 0 (1) 4 5 6 7", "one of four came back: \(told(window.items))")
        window.select(.line(4))
        press(window, 9, "v")
        expect(told(window.items) == "T 0 (1) 4 5 6 7" && window.current == .line(4) && window.look(.line(4)).isStruck && window.review.changes == 0, "it stays: \(told(window.items)) \(String(describing: window.current))")
        press(window, 9, "v")
        expect(window.review.choices.on == [true, false, false, false, true, true, true, true] && said(window, "Back in: “My uncle had one just like it.”   ⌘Z"), "and only that one comes back: \(window.review.choices.on)")
        // V on a gap brings back what is worth something in it, and V again takes the same out.
        window.select(.gap(1))
        press(window, 9, "v")
        expect(window.review.choices.on == [true, true, true, false, true, true, true, true], "a gap: \(window.review.choices.on)")
        press(window, 9, "v")
        expect(window.review.choices.on == [true, false, false, false, true, true, true, true] && said(window, "Out: 2 lines   ⌘Z"), "and again: \(window.review.choices.on)")
        // Where nothing was changed, nothing stays.
        window.startOver(nil)
        expect(told(window.items) == "T 0 (1) 5 6 7" && window.review.changes == 0 && window.current == .gap(1), "as it was picked: \(told(window.items)) \(String(describing: window.current))")
        window.leave(.later)

        // A story that went lies in two clips. V puts back all of it.
        window = open(cut { ($0.keep, $0.once, $0.unsure) = ([2, 3, 4, 9], [.init(ids: [6, 7], why: "a story.")], []) }, shelf)
        expect(window.review.places.map(\.rows) == [[4, 5]], "one place in two clips: \(window.review.places)")
        press(window, tab)
        press(window, 9, "v")
        expect(window.review.isOn(4) && window.review.isOn(5) && said(window, "Back in: 2 lines   ⌘Z"), "both lines: \(window.review.choices.on) \(text(window))")
        window.leave(.later)

        // What is said when the teaser goes along: by undoing, by a button, and by a take that is too long.
        window = open(cut { $0.unsure = [9] }, shelf)
        window.select(.line(6))
        press(window, 9, "v")
        window.undoChange(nil)
        expect(window.review.opening == [9] && said(window, "The video opens with “Now we turn it on and look at the light.”"), "both are back: \(text(window))")
        window.redoChange(nil)
        expect(window.review.opening.isEmpty && said(window, "No teaser") && !text(window).contains { $0.contains("too long") }, "and gone again: \(text(window))")
        window.undoChange(nil)
        window.select(.line(6))
        find(NSButton.self, in: window.window.contentView!) { $0.title == "Take It Out" }?.performClick(nil)
        expect(window.review.opening.isEmpty && said(window, "Out: “Now we turn it on and look at the light.”, and the teaser with it   ⌘Z"), "by the button: \(text(window))")
        window.leave(.later)
        let long = "This is the first lamp I ever bought " + String(repeating: "and it is a very good lamp ", count: 6)
        window = open(cut { _ in }.with(Self.said(["This is the first lamp I ever bought and it is a very good lamp.", long + "too.", "And the battery is fine."]), keep: [1, 3]), shelf)
        expect(window.review.rows.first?.usable.count == 2, "two takes of a line: \(window.review.rows.map(\.line.takes))")
        press(window, 17, "t")
        press(window, right)
        expect(window.review.opening.isEmpty && said(window, "This take is too long for a teaser, so there is none now   ⌘Z"), "too long: \(window.review.opening) \(text(window))")
        window.leave(.later)

        // Two lines that say the same: V is for the one that is heard, and not for both.
        let twice = ["This is the best screen I have ever seen on a phone.", "And the battery is fine.", "This is the best screen I have ever seen."]
        window = open(cut { _ in }.with(Self.said(twice), keep: [1, 2, 3]), shelf)
        expect(window.review.places.map(\.kind) == [.twice], "one place: \(window.review.places)")
        press(window, tab)
        press(window, 9, "v")
        expect(window.review.choices.on.prefix(3) == [false, true, true] && window.review.changes == 1, "only the first one: \(window.review.choices.on)")
        window.leave(.later)

        // The words that were taken out of a line do not come back with the teaser.
        window = open(cut { _ in }.with(Self.said(["Now the screen of this phone is", "bigger than", "the one before it."], pause: 0.5), keep: [1, 2, 3]), shelf)
        func box(_ title: String, in view: NSView) -> NSButton? { for own in view.subviews { if let found = own as? NSButton, found.title == title { return found }; if let found = box(title, in: own) { return found } }; return nil }
        box("bigger than", in: window.window.contentView!)?.performClick(nil)
        expect(said(window, "Out: “bigger than”   ⌘Z"), "a part: \(text(window))")
        press(window, 17, "t")
        expect(window.review.opening == [1, 3] && !window.review.isIn(2), "without it: \(window.review.opening)")
        window.leave(.later)

        // A word that gets a bleep in the project is red, and named beside the list. In the teaser more of them do. (Turned by thirteen letters.)
        func turned(_ word: String) -> String { String(String.UnicodeScalarView(word.unicodeScalars.map { UnicodeScalar(($0.value - 97 + 13) % 26 + 97)! })) }
        let slur = turned("avttref"), oath = turned("shpxvat")
        window = open(cut { _ in }.with(Self.said(["Nobody here says \(slur), and nobody should.", "This \(oath) lamp does not work."]), keep: [1, 2]), shelf)
        func red(_ item: ReviewList.Item) -> [String] { let look = window.look(item), text = ReviewRowView.text(look); return look.bleeps.filter { text.attribute(.foregroundColor, at: $0.location, effectiveRange: nil) as? NSColor == .systemRed }.map { (look.words as NSString).substring(with: $0) } }
        expect(red(.line(0)) == [slur + ","] && red(.line(1)).isEmpty && said(window, "Gets a bleep in the project: “\(slur)”"), "which word: \(red(.line(0))) \(text(window).count)")
        window.select(.line(1))
        expect(!text(window).contains { $0.hasPrefix("Gets a bleep") }, "none in the other line")
        press(window, 17, "t")
        window.select(.teaser)
        expect(red(.teaser) == [oath] && said(window, "Gets a bleep in the project: “\(oath)”"), "in the teaser: \(red(.teaser))")
        window.select(.line(0))
        press(window, 9, "v")
        expect(red(.line(0)).isEmpty && !text(window).contains { $0.hasPrefix("Gets a bleep") }, "a line that went needs none")
        window.leave(.later)

        // A key that means something in Final Cut and nothing here makes no sound.
        window = open(cut(), shelf)
        let plain = class_getInstanceMethod(NSResponder.self, #selector(NSResponder.noResponder(for:)))!, before = method_getImplementation(plain)
        nonisolated(unsafe) var beeps = 0
        let count: @convention(block) (AnyObject, Selector) -> Void = { _, _ in beeps += 1 }
        method_setImplementation(plain, imp_implementationWithBlock(count))
        for (code, letter) in [(34, "i"), (31, "o"), (1, "s"), (45, "n"), (11, "b"), (46, "m")] as [(UInt16, String)] { press(window, code, letter) }
        method_setImplementation(plain, before)
        expect(beeps == 0 && window.review.changes == 0, "\(beeps) beeps")
        window.leave(.later)
    }

    /// Places worth a look: one is done when it was heard, or when somebody has said what is to become of it.
    @MainActor static func ticked() throws {
        let shelf = Shelf()
        // The window opens, and somebody looks at the list of places. The first line is at hand, not its heading, and Tab plays that one.
        var window = open(cut(), shelf)
        window.show(.looks)
        expect(window.current == .line(4), "not a heading: \(String(describing: window.current))")
        press(window, tab)
        expect(window.current == .line(4) && window.looked.isEmpty, "nobody has heard it yet: \(window.looked)")
        press(window, tab)
        expect(window.current == .line(5) && window.looked == [0], "now somebody has: \(window.looked)")
        press(window, tab)
        expect(window.looked == [0, 1] && text(window).contains { $0.hasPrefix("That was the last one.") }, "and the last one: \(window.looked)")
        window.leave(.later)
        // A line that is a place and is at hand when the window comes up.
        window = open(cut { $0.unsure = [2, 7] }, shelf)
        expect(window.current == .line(0) && window.review.places.first?.rows == [0], "it begins at one")
        press(window, tab)
        expect(window.current == .line(0) && window.looked.isEmpty, "heard first: \(window.looked)")
        press(window, tab)
        expect(window.current == .line(4) && window.looked == [0], "then done: \(window.looked)")
        // A change at a place is an answer too.
        press(window, 9, "v")
        press(window, tab)
        expect(window.looked == [0, 1] && window.current == .line(5), "changed by hand: \(window.looked)")
        window.leave(.later)
    }

    /// What somebody runs into who sees the window for the first time: a word nobody said, false starts, long messages, everything by keyboard.
    @MainActor static func firstTime() throws {
        let shelf = Shelf()
        func has(_ window: ReviewWindow, _ words: String) -> Bool { text(window).contains(words) }
        func views(_ window: ReviewWindow) -> [String] { let bar = find(NSSegmentedControl.self, in: window.window.contentView!)!; return (0..<bar.segmentCount).map { bar.label(forSegment: $0) ?? "" } }

        // Nobody said that. The keyboard stays with the search, and no key changes a line that is not there to be seen.
        var window = open(cut(), shelf), search = find(NSSearchField.self, in: window.window.contentView!)!
        func look(for words: String) { search.stringValue = words; _ = search.sendAction(search.action, to: search.target) }
        window.select(.line(1))
        window.window.makeFirstResponder(search)
        look(for: "grapics")
        let list = find(ReviewTable.self, in: window.window.contentView!)!
        for (name, command) in [("Return", #selector(NSResponder.insertNewline(_:))), ("↓", #selector(NSResponder.moveDown(_:))), ("Tab", #selector(NSResponder.insertTab(_:)))] {
            expect(window.control(search, textView: NSTextView(), doCommandBy: command) && window.window.firstResponder !== list, "\(name) after a word that nobody said")
        }
        window.window.makeFirstResponder(list)
        for (code, letter) in [(delete, ""), (9, "v"), (17, "t"), (right, ""), (left, "")] {
            press(window, code, letter)
            expect(window.review.changes == 0 && window.items.isEmpty, "key \(code) with nothing listed: \(window.review.changes)")
        }
        expect(has(window, "Select a line first."), "and it says so: \(text(window))")
        for words in ["dollars", ""] { look(for: words) }
        expect(window.current == .line(1) && window.review.changes == 0, "and the line is still at hand: \(String(describing: window.current))")
        look(for: "dollars")
        window.window.makeFirstResponder(search)
        expect(window.control(search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))) && window.window.firstResponder === list, "with something found the keyboard goes to it")
        look(for: "")
        // The teaser is not listed either.
        window.select(.teaser)
        look(for: "grapics")
        window.window.makeFirstResponder(list)
        press(window, 9, "v"); press(window, delete)
        expect(window.review.opening == [9], "the teaser stays: \(window.review.opening)")
        look(for: "")
        window.leave(.later)

        // Arrows on a line with one take that is worth using, and a false start: there is nothing else they could be for.
        window = open(cut(), shelf)
        window.select(.line(6))
        expect(window.review.choices.takes[6] == 1, "the finished one: \(window.review.choices.takes[6])")
        press(window, right)
        expect(window.review.choices.takes[6] == 0, "the false start: \(window.review.choices.takes[6])")
        press(window, right)
        expect(window.review.choices.takes[6] == 1 && window.review.changes == 0, "and around: \(window.review.choices.takes[6])")
        press(window, left)
        expect(window.review.choices.takes[6] == 0, "backwards")
        press(window, left)
        window.select(.line(1))
        press(window, right)
        expect(window.review.changes == 0 && has(window, "This was said only once."), "nothing to choose from: \(text(window))")
        window.leave(.later)
        // Two that are worth using and one that is not: the arrows compare the two, and ⇧ goes through all of them.
        window = open(cut { _ in }.with(Self.said(["Now we turn it on and-", "Now we turn it on and look at the light.", "Now we turn it on and look at the light again."]), keep: [3]), shelf)
        let tries = window.review.rows.first?.line.takes ?? [], usable = window.review.rows.first?.usable ?? []
        expect(tries == [[1], [2], [3]] && usable == [1, 2], "three tries: \(tries) \(usable)")
        func through(_ code: UInt16, _ count: Int, _ flags: NSEvent.ModifierFlags = []) -> [Int] { (0..<count).map { _ in press(window, code, "", flags); return window.review.choices.takes[0] } }
        expect(through(right, 3) == [1, 2, 1], "two of them"); _ = through(right, 1)
        expect(through(right, 4, .shift) == [0, 1, 2, 0], "all of them")
        // From a false start on to the first or the last that is worth using.
        expect(through(right, 1) == [1], "forwards from a false start"); _ = through(left, 1, .shift)
        expect(window.review.choices.takes[0] == 0 && through(left, 1) == [2], "backwards from a false start")
        window.leave(.later)

        // A click on a take leaves the panel where it was scrolled to: a second click there is for the same take.
        window = open(cut { _ in }.with(Self.said((1...9).map { "Now we turn it on and look at the light, and that was number \($0) of them all." } + ["And the battery is fine."]), keep: [9, 10]), shelf)
        window.window.setContentSize(NSSize(width: 900, height: 560))
        window.window.contentView?.layoutSubtreeIfNeeded()
        let panel = find(NSScrollView.self, in: window.window.contentView!) { $0.documentView is ReviewStack }!
        func card(_ words: String) -> ReviewCard? { find(ReviewCard.self, in: panel) { $0.accessibilityLabel()?.contains(words) == true } }
        func place(_ words: String) -> CGFloat { panel.layoutSubtreeIfNeeded(); return card(words).map { $0.convert($0.bounds, to: panel).minY } ?? -1 }
        panel.contentView.scroll(to: NSPoint(x: 0, y: 180))
        let before = place("number 5")
        _ = card("number 5")?.accessibilityPerformPress()
        expect(window.review.choices.takes[0] == 4 && panel.contentView.bounds.minY == 180 && abs(place("number 5") - before) < 1, "still under the pointer: \(before), \(place("number 5")), at \(panel.contentView.bounds.minY)")
        window.select(.line(0))
        expect(panel.contentView.bounds.minY == 180, "the same line once more")
        window.select(.line(1))
        expect(panel.contentView.bounds.minY == 0, "another line begins at the top: \(panel.contentView.bounds.minY)")
        window.leave(.later)

        // Beside a gap it says what is in it, and what → and ← do.
        window = open(cut(), shelf)
        window.select(.gap(3))
        expect(has(window, "1 line went here. → opens this to choose, V puts it back."), "a closed gap: \(text(window))")
        press(window, right)
        window.select(.gap(3))
        expect(has(window, "1 line went here. ← closes this again, V puts it back."), "an open one: \(text(window))")
        window.leave(.later)
        window = open(cut { _ in }.with(Self.said(["One line that stays here."]), keep: [1], in: [5, 30]), shelf)
        window.select(window.items.last)
        expect(has(window, "1 shot went here. → opens this to choose, V puts it back."), "a shot: \(text(window))")
        window.leave(.later)

        // What changed in the length is the difference of the two lengths that are shown.
        window = open(cut(), shelf)
        func seconds(_ clock: String) -> Int { clock.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } }
        let picked = Int(window.run.seconds)
        expect(has(window, "as picked, from 0:58"), "nothing changed: \(text(window))")
        for row in [0, 1, 2, 5, 6, 0, 2, 1] {
            window.select(.line(row))
            press(window, 9, "v")
            guard window.review.changes > 0, let shown = text(window).first(where: { $0.hasPrefix("\(MixReport.count(window.review.changes, "change"))") }), let length = text(window).first(where: { $0.first?.isNumber == true && $0.contains(":") }) else { continue }
            let difference = shown.components(separatedBy: ", ").last ?? "", number = shown.contains(", ") ? seconds(String(difference.dropFirst())) * (difference.hasPrefix("−") ? -1 : 1) : 0
            expect(seconds(length) - picked == number && !shown.contains("0:00"), "\(picked) s became \(length), and it says “\(shown)”")
        }
        window.leave(.later)

        // Places that are done say so, and the view counts the others.
        window = open(cut(), shelf)
        window.show(.looks)
        expect(views(window) == ["The Video", "Worth a Look 2", "Other Takes 1", "Everything"] && !window.look(.reason(0)).isDone, "two places: \(views(window))")
        press(window, tab); press(window, tab)
        expect(window.look(.reason(0)).isDone && !window.look(.reason(1)).isDone && views(window)[1] == "Worth a Look 1", "one is done: \(views(window))")
        expect(ReviewRowView.text(window.look(.reason(0))).string.hasPrefix("✓") && !ReviewRowView.text(window.look(.reason(1))).string.hasPrefix("✓"), "with a mark")
        press(window, tab)
        expect(views(window)[1] == "Worth a Look ✓" && find(NSSegmentedControl.self, in: window.window.contentView!)!.isEnabled(forSegment: 1), "and all of them: \(views(window))")
        window.leave(.later)

        // Whoever has no hand on the mouse has the menus: the views, the pace and the parts of a line.
        window = open(cut { _ in }.with(Self.said(["Now the screen of this phone is", "bigger than", "the one before it."], pause: 0.5) + Self.said(["And the battery is fine."], in: 0, from: 4).map { var one = $0; one.stretch = EditStretch(start: 30, end: 32); return one }, keep: [1, 2, 3, 4]), shelf)
        let menus = ReviewApp.menu(window).items.compactMap(\.submenu)
        func item(_ title: String) -> NSMenuItem? { menus.flatMap(\.items).first { $0.title == title } }
        func choose(_ item: NSMenuItem?) { guard let item, let menu = item.menu else { expect(false, "no such item"); return }; menu.update(); if item.isEnabled { menu.performActionForItem(at: menu.index(of: item)) } else { expect(false, "“\(item.title)” is pale") } }
        choose(item("Everything"))
        expect(window.list.view == .all && item("Everything")?.keyEquivalent == "4" && item("The Video")?.keyEquivalent == "1", "⌘4: \(window.list.view)")
        item("Other Takes")?.menu?.update()
        expect(item("Other Takes")?.isEnabled == false && item("Everything")?.state == .on && item("The Video")?.state == .off, "nothing was said twice")
        choose(item("Shorter Pauses"))
        expect(window.review.choices.pauses == .short, "a shorter one: \(window.review.choices.pauses)")
        item("Shorter Pauses")?.menu?.update()
        expect(item("Shorter Pauses")?.state == .on && item("Pauses as Usual")?.state == .off, "with a mark")
        choose(item("Pauses as Usual"))
        expect(window.review.changes == 0, "and back")
        choose(item("The Video"))
        window.select(.line(0))
        let parts = item("Parts of It")?.submenu
        parts?.delegate?.menuNeedsUpdate?(parts!)
        expect(parts?.items.map(\.title) == ["Now the screen of this phone is", "bigger than", "the one before it."] && parts?.items.allSatisfy { $0.state == .on } == true, "its parts: \(parts?.items.map(\.title) ?? [])")
        if let two = parts?.items.dropFirst().first { window.partByMenu(two) }
        expect(!window.review.isIn(2) && window.review.isIn(1) && has(window, "Out: “bigger than”   ⌘Z"), "one is out: \(text(window))")
        parts?.delegate?.menuNeedsUpdate?(parts!)
        expect(parts?.items.map(\.state) == [.on, .off, .on], "and has no mark")
        if let two = parts?.items.dropFirst().first { window.partByMenu(two) }
        expect(window.review.isIn(2) && window.review.changes == 0, "back in")
        window.select(.line(window.review.rows.firstIndex { $0.line.ids == [4] }!))
        parts?.delegate?.menuNeedsUpdate?(parts!)
        expect(parts?.items.count == 1 && parts?.items.first?.action == nil, "a line in one piece: \(parts?.items.map(\.title) ?? [])")
        window.leave(.later)

        // Whatever is said at the bottom can be read to its end, also in a small window, and the button before it does not move.
        for size in [NSSize(width: 1180, height: 760), NSSize(width: 900, height: 560)] {
            let window = ReviewWindow(cut(), size: size) { _, _ in }
            func field(_ words: String) -> NSTextField? { find(NSTextField.self, in: window.window.contentView!) { $0.stringValue == words && !$0.isHidden } }
            func button() -> NSButton? { find(NSButton.self, in: window.window.contentView!) { $0.title == "Show Me" } }
            window.window.contentView?.layoutSubtreeIfNeeded()
            let begins = button()?.frame.minX
            for (words, seconds) in [("Your last changes could not be saved. Press Later again to close anyway. You don’t have permission to save the file “changes.json” in the folder “tech-2aa91c07d3-20261224-022352-480”.", 60.0),
                                     ("Connect the drive with the library “Everything of this summer” first. If you have moved it, close this window and choose Editing Assistant, then Tech, on the same clips again.", 15),
                                     ("Connect the drive with the files of A001_12200213_C001, A001_12200220_C004, A001_12200231_C012 and 14 more clips first, or take out what is from there.", 15),
                                     ("FCP Toolkit had to start again, so this window closes. Your picks are kept: choose Editing Assistant, then Tech, on the same clips to go on.", 60),
                                     ("Back in for the teaser: “And it has the best battery I… ever seen on one of these”   ⌘Z", 6), ("The lines of these teasers are not in the video. A click on one brings its line back.", 6)] {
                window.say(words, for: seconds)
                window.window.contentView?.layoutSubtreeIfNeeded()
                guard let field = field(words), let cell = field.cell else { expect(false, "it says something else"); continue }
                let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.frame.width, height: 1000)).height, pauses = find(NSPopUpButton.self, in: window.window.contentView!)!
                field.maximumNumberOfLines = 0
                let whole = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.frame.width, height: 1000)).height
                field.maximumNumberOfLines = 3
                expect(whole <= field.frame.height + 1 && needed <= 50, "\(size.width) wide, in \(field.frame.size) it needs \(whole): \(words)")
                expect(field.frame.maxX < pauses.frame.minX - 40 && field.frame.minY >= 0, "\(size.width) wide, beside the pauses: \(field.frame)")
                expect(button()?.isHidden == (seconds >= 15) && (button()?.isHidden == true || button()?.frame.minX == begins && field.frame.minX > (button()?.frame.maxX ?? 0)), "\(size.width) wide, the button: \(String(describing: button()?.frame))")
            }
            window.leave(.later)
        }
    }

    /// Somebody comes from the finished project, at one of its lines.
    @MainActor static func fromProject() {
        let window = open(cut(), Shelf())
        func go(_ file: Int, _ phrase: Int) { window.go(to: .init(media: "file-\(file)", second: (window.review.phrase(phrase)?.stretch.start ?? 0) + 0.3)) }
        go(1, 7)
        expect(window.current == .line(5), "a line: \(String(describing: window.current))")
        go(0, 6)
        expect(window.current == .line(4) && told(window.items).contains("(3) 3 4"), "one that went, and its gap is open: \(told(window.items))")
        go(0, 1)
        expect(window.current == .line(0) && window.review.changes == 0, "by another take of it")
        window.show(.looks)
        go(0, 4)
        expect(window.current == .line(2) && told(window.items).hasPrefix("T 0 1 2"), "one that is not in this view: \(told(window.items))")
        window.go(to: .init(media: "somebody else's", second: 3))
        expect(window.current == .line(2), "a file that is not in the cut")
        window.leave(.later)
        // What the helper writes, and what the window makes of it.
        let spot = EditReview.Spot(media: "A name with spaces/7F&", second: 12.25)
        expect(ReviewApp.spot(in: ReviewApp.call(spot)) == spot && ReviewApp.call(nil) == "show\n" && ReviewApp.spot(in: "show\n") == nil && ReviewApp.spot(in: "") == nil, "a call: \(ReviewApp.call(spot))")
        expect(ReviewApp.closes(ReviewApp.close) && ReviewApp.closes("show\nclose\n") && !ReviewApp.closes("show 1 close\n") && !ReviewApp.closes("show\n") && !ReviewApp.closes(""), "when it is to close")
        expect(ReviewApp.spot(in: "show 1 one\nshow 2.5 two\n") == .init(media: "two", second: 2.5) && ReviewApp.spot(in: "show x y\n") == nil, "two of them at once")
        expect(ReviewApp.spot(in: "show 1 one\nshow\n") == .init(media: "one", second: 1), "the second one without a place")
    }

    /// Keys that are held down, keyboards with other letters, the search field, and clicks.
    @MainActor static func hands() throws {
        let window = open(cut()), table = find(ReviewTable.self, in: window.window.contentView!)!, search = find(NSSearchField.self, in: window.window.contentView!)!
        // Tab held down ticks off nothing, and V held down is one V.
        press(window, tab)
        // The keys for whole pages are the list's own, however long they are held.
        for code in [115, 116, 119, 121] as [UInt16] {
            for isHeld in [false, true] {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: isHeld, keyCode: code)!
                expect(find(ReviewTable.self, in: window.window.contentView!)?.pressed(event) == false, "a page: \(code) \(isHeld)")
            }
        }
        for _ in 0..<12 { press(window, tab, isHeld: true); press(window, enter, isHeld: true) }
        expect(window.looked.isEmpty && window.current == .line(4), "Tab held down: \(window.looked) \(String(describing: window.current))")
        window.select(.line(1))
        press(window, 9, "v"); press(window, 9, "v", isHeld: true); press(window, 9, "v", isHeld: true); press(window, delete, isHeld: true)
        expect(!window.review.isOn(1) && window.review.changes == 1, "V held down")
        window.select(.line(0))
        for _ in 0..<3 { press(window, down, isHeld: true) }
        expect(window.current == .gap(3), "an arrow held down goes on: \(String(describing: window.current))")
        window.undoChange(nil)
        // Russian: the key is where V is.
        window.select(.line(1))
        press(window, 9, "м")
        expect(!window.review.isOn(1), "a keyboard with other letters")
        press(window, 9, "М")
        // French: M is where the comma is, and A where Q is. What is on the key counts.
        press(window, 9, "q")
        expect(window.review.isOn(1) && window.review.changes == 0, "a letter that is somewhere else")

        // After a search the keyboard goes back to the list with the first button that is clicked.
        for (name, work) in [("play", { window.playOrPause(nil) }), ("show me", { window.nextPlace(nil) }), ("a change", { window.turnSelected(nil) }), ("undo", { window.undoChange(nil) }), ("backwards", { window.backwards(nil) })] as [(String, () -> Void)] {
            window.window.makeFirstResponder(search)
            expect(!(window.window.firstResponder is ReviewTable), "in the search field")
            work()
            expect(window.window.firstResponder === table, "the keyboard after \(name): \(String(describing: window.window.firstResponder))")
        }
        window.startOver(nil)
        // Nor does a click on any text beside the list take it away.
        window.select(.gap(3))
        for item in [ReviewList.Item.gap(3), .teaser, .line(5), .line(0)] {
            window.select(item)
            let texts = find(NSTextField.self, in: window.window.contentView!) { $0.isSelectable && !($0 is NSSearchField) }
            expect(texts == nil, "a text beside \(item) that takes the keyboard: \(texts?.stringValue ?? "")")
        }

        // A line that was found and went: after the search it is shown where it is, in its gap.
        func look(for words: String) { search.stringValue = words; _ = search.sendAction(search.action, to: search.target) }
        window.select(.gap(3))
        press(window, left)
        look(for: "uncle")
        expect(told(window.items) == "4" && window.current == .line(4), "found: \(told(window.items))")
        expect(window.control(search, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))) && search.stringValue.isEmpty, "Escape ends the search")
        expect(window.current == .line(4) && told(window.items) == "T 0 1 2 (3) 3 4 5 6 7" && window.window.firstResponder === table, "it is shown where it was said: \(told(window.items)) \(String(describing: window.current))")
        look(for: "nobody said this")
        expect(window.items.isEmpty, "nothing")
        look(for: "")
        expect(window.current == .line(4) && window.items.contains(.line(4)), "and still there: \(String(describing: window.current))")

        // A click on a gap opens it. A double click does not close it again.
        window.select(.gap(3))
        press(window, left)
        func click(_ item: ReviewList.Item, _ count: Int) {
            guard let row = window.items.firstIndex(of: item), let event = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 0) else { return }
            table.rowClicked(row, event)
        }
        click(.gap(3), 1)
        expect(told(window.items) == "T 0 1 2 (3) 3 4 5 6 7", "opened: \(told(window.items))")
        click(.gap(3), 2)
        expect(told(window.items) == "T 0 1 2 (3) 3 4 5 6 7", "by a double click: \(told(window.items))")
        click(.gap(3), 1)
        expect(told(window.items) == "T 0 1 2 (3) 5 6 7", "and closed by the next one: \(told(window.items))")
        window.leave(.later)
    }

    /// The window can be made larger and smaller, whatever stands beside the list.
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 | (state << 31) & 0xFFFF_FFFF_0000_0000 }
        mutating func below(_ end: Int) -> Int { Int(next() % UInt64(max(1, end))) }
        mutating func chance(_ share: Double) -> Bool { Double(next() % 10_000) < share * 10_000 }
    }

    /// A cut by chance: three clips with lines that were said once or several times, one without sound, and anything picked.
    static func cut(by dice: inout Dice) -> EditReviews.Cut {
        let lines = ["This is the first lamp I ever bought.", "It costs forty dollars in the store.", "And it is made of brass.", "My uncle had one just like it.", "Here you can see the switch at the back.",
                     "Now we turn it on and look at the light.", "It gets very hot after an hour.", "The cable is two meters long.", "I would not put this in a bathroom."]
        var phrases = [EditPhrase](), lengths = [Double]()
        for clip in 0..<3 {
            var said = [String]()
            for _ in 0..<dice.below(8) {
                let line = lines[dice.below(lines.count)]
                if dice.chance(0.25) { said.append(line.split(separator: " ").prefix(4).joined(separator: " ") + "-") }
                if dice.chance(0.1) { said.append("Uh.") }
                said.append(line)
                if dice.chance(0.2) { said.append(line) }
            }
            let own = Self.said(said, in: clip, from: phrases.count + 1, pause: [0.4, 1, 6][dice.below(3)])
            phrases += own
            lengths.append((own.last?.stretch.end ?? 5) + 3)
        }
        var made = cut(), decision = EditDecision()
        for phrase in phrases {
            if dice.chance(0.55) { decision.keep.insert(phrase.id); if dice.chance(0.2) { decision.unsure.insert(phrase.id) } } else if dice.chance(0.3) { decision.once.append(.init(ids: [phrase.id], why: "a story.")) }
            if dice.chance(0.1) { decision.careful.append(.init(ids: [phrase.id], why: "a name.")) }
        }
        if let first = decision.keep.sorted().last, dice.chance(0.7) { decision.opening = [first] }
        if let other = decision.keep.sorted().first, dice.chance(0.5) { decision.openings = [other] }
        let shoot = shoot(lengths + [6], mute: [3]), review = EditReview(shoot, phrases: phrases, decided: decision, style: dice.chance(0.5) ? .tech : .vlog)
        (made.job.shoot, made.review, made.thought.shoot, made.thought.phrases, made.thought.decision, made.seconds) = (shoot, review, shoot, phrases, decision, review.seconds)
        return made
    }

    /// Keys, clicks and buttons by chance. Whatever was done before, a key changes what is lit up and nothing else, the list, the video and
    /// the picks belong together, and everything can be taken back.
    @MainActor static func walk() {
        var dice = Dice(state: UInt64(ProcessInfo.processInfo.environment["WALK"] ?? "") ?? 1), done = [String: Int]()
        for round in 0..<40 {
            let made = cut(by: &dice), shelf = Shelf()
            guard made.review.rows.count > 2 else { continue }
            let window = open(made, shelf), content = window.window.contentView!, table = find(ReviewTable.self, in: content)!, search = find(NSSearchField.self, in: content)!, pauses = find(NSPopUpButton.self, in: content) { $0.accessibilityLabel() == "Pauses" }!
            func every<View: NSView>(_ kind: View.Type, in view: NSView, _ fits: (View) -> Bool) -> [View] { view.subviews.flatMap { own in ((own as? View).map { fits($0) ? [$0] : [] } ?? []) + every(kind, in: own, fits) } }
            var path = [String]()
            for _ in 0..<40 {
                let before = window.review, chosen = table.selectedRowIndexes.compactMap { window.items.indices.contains($0) ? window.items[$0] : nil }, start = failures
                var name = "", rows: [Int]?
                /// The lines a key is for: those that are lit up, or what is worth something in the one gap that is.
                func meant() -> [Int] {
                    let lines = chosen.compactMap { if case .line(let row) = $0 { row } else { nil } }
                    guard lines.isEmpty else { return lines }
                    let gaps = window.list.gaps(before)
                    return chosen.flatMap { item in
                        guard case .gap(let first) = item, let all = gaps[first] else { return [Int]() }
                        let worth = all.filter { before.matters[$0] }
                        return worth.isEmpty ? all : worth
                    }
                }
                let onTeaser = chosen == [.teaser]
                switch dice.below(20) {
                case 0, 1: name = "↓"; press(window, down); rows = []
                case 2: name = "↑"; press(window, up); rows = []
                case 3, 4, 5:
                    name = "V"
                    press(window, 9, "v")
                    guard !onTeaser else { expect(before.opening.isEmpty != window.review.opening.isEmpty || before.teasers.isEmpty, "the teaser"); break }
                    rows = meant()
                    let isOff = rows!.allSatisfy(before.isOn), isOne = Set(rows!.map(before.isOn)).count == 1, after = window.review
                    expect(rows!.allSatisfy { after.isOn($0) == !isOff } && after.choices.takes == before.choices.takes, "V is for what is lit up, \(rows!): \(after.choices.on)")
                    if isOne, !rows!.isEmpty {
                        press(window, 9, "v")
                        expect(window.review.choices == before.choices, "V and V are nothing, \(rows!): \(window.review.choices.on) \(window.review.choices.opening)")
                        press(window, 9, "v")
                        expect(window.review.choices == after.choices, "and once more, \(rows!): \(window.review.choices.on)")
                    }
                case 6:
                    name = "⌫"
                    press(window, delete)
                    if !onTeaser { rows = meant(); expect(rows!.allSatisfy { !window.review.isOn($0) }, "Delete takes out, \(rows!): \(window.review.choices.on)") }
                case 7, 8:
                    name = ["←", "→"][dice.below(2)]
                    press(window, name == "←" ? left : right, "", dice.chance(0.3) ? .shift : [])
                    if !onTeaser { if case .line(let row)? = window.current { rows = [row] } else { rows = [] } }
                case 9:
                    name = "T"
                    let row = meant().first
                    press(window, 17, "t")
                    if !onTeaser { rows = row.map { [$0] } ?? [] }
                case 10, 11: name = "⇥"; press(window, tab); rows = []
                case 12: name = "⇧⇥"; press(window, tab, "", .shift); rows = []
                case 13: name = "view"; window.show(ReviewList.View.allCases[dice.below(4)]); rows = []
                case 14:
                    name = "search"
                    search.stringValue = ["", "", "lamp", "the", "nobody said this"][dice.below(5)]
                    _ = search.sendAction(search.action, to: search.target)
                    if search.stringValue.isEmpty { window.window.makeFirstResponder(table) } else { _ = window.control(search, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))) }
                    if !(window.window.firstResponder is ReviewTable) { search.stringValue = ""; _ = search.sendAction(search.action, to: search.target); window.window.makeFirstResponder(table) }
                    rows = []
                case 15:
                    name = "click"
                    let place = window.items.indices.filter { if case .reason = window.items[$0] { false } else { true } }.randomElement(using: &dice)
                    if let place { window.select(window.items[place], extending: dice.chance(0.4)) }
                    rows = []
                case 16:
                    name = "box"
                    let lines = window.items.indices.filter { if case .line = window.items[$0] { true } else { false } }
                    if let place = lines.randomElement(using: &dice), case .line(let row) = window.items[place] {
                        (window.tableView(table, viewFor: nil, row: place) as? ReviewRowView)?.checked()
                        rows = [row]
                        expect(window.review.isOn(row) != before.isOn(row) && window.current == .line(row), "a box, \(row): \(window.review.choices.on) \(String(describing: window.current))")
                    }
                case 17:
                    name = "card"
                    if let card = every(ReviewCard.self, in: content, { _ in true }).randomElement(using: &dice) { if case .line(let row)? = window.current { rows = [row] }; _ = card.accessibilityPerformPress() }
                case 18:
                    name = "answer"
                    let answers = every(NSButton.self, in: content) { ["Leave It Out", "Leave Them Out", "Put It Back", "Put Them Back", "Keep It", "Keep Them", "Take It Out", "Take Them Out", "Keep Both", "Take Out the First", "Take Out the Second"].contains($0.title) }
                    if let button = answers.randomElement(using: &dice), case .line(let row)? = window.current { rows = before.places.first { $0.rows.contains(row) }?.rows; button.performClick(nil) } else { rows = [] }
                default:
                    name = "pauses"
                    pauses.selectItem(at: dice.below(3))
                    _ = pauses.sendAction(pauses.action, to: pauses.target)
                    rows = []
                }
                path.append(name)
                done[name, default: 0] += 1
                let after = window.review
                // Nothing else has changed. A teaser may bring its own lines back.
                if let rows { expect(after.rows.indices.allSatisfy { rows.contains($0) || (after.isOn($0) == before.isOn($0) && after.choices.takes[$0] == before.choices.takes[$0]) }, "only \(rows): \(before.choices.on) \(after.choices.on)") }
                // The list, the row at hand, the video and what is lit up belong together.
                expect(window.items == window.list.items(after) && window.run.pieces == after.run().pieces, "the list and the video: \(told(window.items)) \(told(window.list.items(after)))")
                if !window.items.isEmpty {
                    let place = window.current.flatMap { window.items.firstIndex(of: $0) }
                    expect(place.map(table.selectedRowIndexes.contains) == true, "at hand is \(String(describing: window.current)), lit up \(table.selectedRowIndexes.map { $0 }) of \(told(window.items))")
                }
                if after.choices != before.choices, name != "V" {
                    window.undoChange(nil)
                    expect(window.review.choices == before.choices, "taken back")
                    window.redoChange(nil)
                    expect(window.review.choices == after.choices, "and done again")
                }
                if failures > start { print("  round \(round): \(path.joined(separator: " ")), lit up \(told(chosen)), rows \(before.rows.map { $0.line.takes.count })"); break }
            }
            let end = window.review.choices
            window.leave(.later)
            expect(shelf.last?.choices == end, "everything is kept")
            if failures > 5 { return }
        }
        expect(done.count == 16 && done.values.allSatisfy { $0 > 10 }, "every kind of thing was done: \(done)")
    }

    /// The same while films play. A key is for what is heard or was heard half a second ago, and what went is not heard again.
    @MainActor static func walkPlaying() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var dice = Dice(state: UInt64(ProcessInfo.processInfo.environment["WALK"] ?? "") ?? 1), cuts = [EditReviews.Cut]()
        // Two players each. With many more of them macOS's own part for sound and pictures stops now and then, for all at once.
        while cuts.count < 4 {
            var made = cut(by: &dice)
            guard made.review.rows.filter({ $0.kind == .line }).count > 5, made.review.seconds > 10 else { continue }
            made.job.files = []
            for (index, recording) in made.job.shoot.recordings.enumerated() { made.job.files.append(try await film("walk-\(cuts.count)-\(index).mov", CGSize(width: 208, height: 120), frames: Int(recording.seconds * 30), clip: index + 1, isSilent: true)) }
            cuts.append(made)
        }
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        func wander(_ number: Int, _ made: EditReviews.Cut, _ seed: UInt64) async {
            var dice = Dice(state: seed), heard = [(at: TimeInterval, item: ReviewList.Item)](), path = [String](), changed = 0.0, still = 0.0, moment = -1.0, alone = Set<Int>()
            let window = open(made), content = window.window.contentView!, table = find(ReviewTable.self, in: content)!
            window.open()
            while !window.isOpen { try? await Task.sleep(nanoseconds: 20_000_000) }
            func fault(_ what: String, line: Int = #line) { expect(false, "window \(number), \(what). \(path.suffix(14).joined(separator: " "))\n    \(log.suffix(12).joined(separator: "\n    "))", line: line) }
            var log = [String]()
            func state() -> String { "\(String(format: "%.2f", now() - began)) at \(String(format: "%.2f", window.screen.seconds)) of \(String(format: "%.2f", window.run.seconds)) ×\(window.screen.rate) to \(window.screen.stop.map { String(format: "%.2f", $0) } ?? "–")\(window.screen.isWaiting ? " waiting" : ""), heard \(window.audible.map { told([$0]) } ?? "–"), lit \(told(table.selectedRowIndexes.compactMap { window.items.indices.contains($0) ? window.items[$0] : nil }))" }
            let began = now()
            for _ in 0..<150 {
                // Some keys come quickly, and most after a while.
                let until = now() + (dice.chance(0.3) ? 0.05 : 0.2 + Double(dice.below(1400)) / 1000)
                while now() < until {
                    try? await Task.sleep(nanoseconds: 12_000_000)
                    guard let item = window.audible else {
                        if window.screen.isPlaying, window.screen.isWaiting { if still == 0 { still = now() } else if now() - still > 6 { fault("nothing comes any more"); return } } else { still = 0 }
                        continue
                    }
                    if window.screen.seconds != moment { (moment, still) = (window.screen.seconds, now()) } else if now() - still > 6 { fault("it hangs at \(moment)"); return }
                    if heard.last?.item != item { heard.append((now(), item)) }
                    // What went is only heard by itself, and once more by somebody who goes back over it from there.
                    guard case .line(let row) = item, !window.review.isOn(row) else { continue }
                    if window.screen.stop != nil { alone.insert(row) } else if !alone.contains(row), now() - changed > 0.8, now() - heard.last!.at > 0.15 { fault("line \(row) went and is heard at \(window.screen.seconds)"); return }
                }
                let before = window.review, chosen = Set(table.selectedRowIndexes.compactMap { window.items.indices.contains($0) ? window.items[$0] : nil }), isOn = window.audible != nil, isAlone = window.screen.stop != nil
                // What went and is lit up is heard when somebody plays from there.
                for case .line(let row) in chosen where !before.isOn(row) { alone.insert(row) }
                // What was heard in the last half second, and a little more for how long this took.
                let ears = heard.enumerated().filter { $0.offset == heard.count - 1 || now() - heard[$0.offset + 1].at < 0.75 }.map(\.element.item)
                var name = "", isMeant = false
                let was = state()
                switch dice.below(16) {
                case 0, 1, 2: name = "V"; isMeant = true; press(window, 9, "v")
                case 3: name = "⌫"; isMeant = true; press(window, delete)
                case 4: name = "→"; isMeant = true; press(window, right)
                case 5: name = "T"; isMeant = true; press(window, 17, "t")
                case 6: name = "⇥"; press(window, tab)
                case 7: name = "/"; press(window, 44, "/")
                case 8: name = "J"; press(window, 38, "j")
                case 9: name = "L"; press(window, 37, "l")
                case 10: name = "↓"; press(window, down)
                case 11: name = "⌘Z"; window.undoChange(nil)
                case 12: name = "click"; if let item = window.items.filter({ if case .line = $0 { true } else { false } }).randomElement(using: &dice) { window.select(item) }
                default: name = "Space"; if !window.screen.isPlaying || dice.chance(0.15) { press(window, space) }
                }
                path.append("\(name)\(isOn ? isAlone ? "·" : "♪" : "")")
                log.append("\(was) | \(name) | \(state()) out \(window.review.rows.indices.filter { !window.review.isOn($0) })")
                let after = window.review, rows = after.rows.indices.filter { after.isOn($0) != before.isOn($0) || after.choices.takes[$0] != before.choices.takes[$0] }
                if after.choices != before.choices { changed = now() }
                alone.subtract(rows)
                guard isMeant, isOn else { continue }
                // Something that was heard a moment ago, or is lit up while a line is played by itself or when nothing that is heard is listed.
                let isHeard = rows.allSatisfy { ears.contains(.line($0)) }, isLit = rows.allSatisfy { chosen.contains(.line($0)) || chosen.contains { if case .gap = $0 { true } else { false } } }
                if name != "T", !(isHeard || (isLit && (isAlone || chosen.count > 1 || !ears.contains(where: before.isListed(window))))) { fault("\(name) changed \(rows), heard were \(told(ears)), lit up \(told(Array(chosen))), teaser \(before.opening) \(after.opening), \(text(window).filter { $0.contains("⌘Z") })"); return }
            }
            window.leave(.later)
        }
        await withTaskGroup(of: Void.self) { group in
            for (number, made) in cuts.enumerated() { let seed = dice.next(); group.addTask { @MainActor in await wander(number, made, seed) } }
        }
    }

    @MainActor static func sizes() {
        let long = "And there is one more thing about this that nobody would have expected from a company of that size in that year, honestly"
        for (name, item, cut) in [("takes", .line(0), Self.cut()), ("teasers", .teaser, Self.cut()), ("a gap", .gap(3), Self.cut()), ("a place", .line(5), Self.cut()),
                                  ("parts", .line(0), Self.cut().with(said([long, long, long], pause: 0.5), keep: [1, 2, 3]))] as [(String, ReviewList.Item, EditReviews.Cut)] {
            let window = open(cut)
            window.select(item)
            for width in [1470, 1180, 1920, 1180, 2400, 960, 900] as [CGFloat] {
                window.window.setContentSize(NSSize(width: width, height: 760))
                window.window.contentView?.layoutSubtreeIfNeeded()
                let now = window.window.contentView!.bounds.width
                expect(now == width, "\(width) wide with \(name) beside the list: \(now)")
                if let card = find(ReviewCard.self, in: window.window.contentView!), let screen = Optional(window.screen) { expect(card.bounds.width <= screen.bounds.width && card.bounds.width > screen.bounds.width - 30, "a card as wide as the picture: \(card.bounds.width) of \(screen.bounds.width)") }
            }
            window.leave(.later)
        }
        // Half of a small display, wide and flat: the picture leaves room for the takes.
        let flat = ReviewWindow(cut(), size: NSSize(width: 1470, height: 560)) { _, _ in }
        flat.window.contentView?.layoutSubtreeIfNeeded()
        let beside = find(NSScrollView.self, in: flat.window.contentView!) { $0.documentView is ReviewStack }?.frame.height ?? 0
        expect(beside > 110, "\(beside) points beside the list in a flat window")
        flat.leave(.later)
    }

    /// What the keys do while it plays. Every part has a window of its own, and all of them play at the same time. Nothing is heard.
    @MainActor static func playing() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Every frame of every speed is met exactly, or a still picture would be the last one of the clip before.
        for frame in [RationalTime(1001, 24000), RationalTime(1, 24), RationalTime(1, 25), RationalTime(1001, 30000), RationalTime(1, 30), RationalTime(1, 50), RationalTime(1001, 60000), RationalTime(1, 60)] {
            let wrong = (0..<200_000).filter { ReviewScreen.time(Double($0) * Double(frame.value) / Double(frame.timescale)) != CMTime(value: Int64($0) * Int64(frame.value), timescale: Int32(frame.timescale)) }.count
            expect(wrong == 0, "\(wrong) frames missed at \(frame)")
        }
        let size = CGSize(width: 416, height: 240)
        async let one = film("one.mov", size, frames: 900, clip: 1, isSilent: true), two = film("two.mov", size, frames: 600, clip: 2, isSilent: true), three = film("three.mov", size, frames: 240, clip: 3, isSilent: true)
        let files = try await [one, two, three]

        func until(_ what: String, within seconds: Double = 12, line: Int = #line, _ condition: () -> Bool) async {
            let end = ProcessInfo.processInfo.systemUptime + seconds
            while !condition(), ProcessInfo.processInfo.systemUptime < end { try? await Task.sleep(nanoseconds: 15_000_000) }
            expect(condition(), "\(what)", line: line)
        }
        func ready(_ change: (inout EditDecision) -> Void = { _ in }, with lines: [EditPhrase]? = nil) async -> ReviewWindow {
            var cut = cut(change)
            if let lines { cut = cut.with(lines, keep: Set(lines.map(\.id)), in: [30]) }
            cut.job.files = Array(files.prefix(cut.job.shoot.recordings.count))
            if lines != nil { cut.job.files = [files[0]] }
            let window = open(cut)
            window.open()
            await until("the footage opens") { window.isOpen && !window.screen.isWaiting }
            return window
        }
        /// Where a row begins and ends in the video as it is.
        func begin(_ row: Int, _ window: ReviewWindow) -> Double { window.run.begins[row] ?? -1 }
        func end(_ row: Int, _ window: ReviewWindow) -> Double { window.run.ends[row] ?? -1 }

        // A place is played with a little of what is around it, and stops. Faster does not change where.
        func place() async {
            let window = await ready()
            window.select(.line(5))
            press(window, tab)
            await until("a place plays: \(window.screen.seconds)") { window.screen.isPlaying && !window.screen.isWaiting }
            let from = window.screen.seconds, stop = end(5, window) + 1.2
            expect(from < begin(5, window) - 1 && from > begin(5, window) - 1.7 && abs((window.screen.stop ?? 0) - stop) < 0.01, "it begins at \(from), the line at \(begin(5, window)), and it stops at \(String(describing: window.screen.stop))")
            press(window, 37, "l")
            expect(window.screen.rate == 1.5 && window.screen.stop != nil, "faster, and it stops all the same: \(window.screen.rate)")
            // The footage is opened once more meanwhile, as when a drive comes back.
            window.open()
            await until("and it is over: \(window.screen.seconds)") { !window.screen.isPlaying }
            expect(abs(window.screen.seconds - stop) < 0.4 && window.current == .line(5) && window.looked.isEmpty, "it stopped at \(window.screen.seconds), and was to at \(stop)")
            press(window, 9, "v")
            expect(!window.review.isOn(5), "V is for the place")
            window.leave(.later)
        }

        // V and V again are for the same line, and so is V just after it has ended.
        func twice() async {
            let window = await ready()
            for attempt in 0..<5 {
                window.select(.line(1))
                window.playOrPause(nil)
                await until("the line is heard") { window.screen.isPlaying && window.screen.seconds > begin(1, window) + 0.7 }
                press(window, 9, "v")
                expect(window.review.choices.on[0...2] == [true, false, true], "the line that is heard: \(window.review.choices.on)")
                let pressed = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(nanoseconds: 260_000_000)
                press(window, 9, "v")
                window.quiet()
                // Somebody else had the Mac for so long that this was no quick press.
                if ProcessInfo.processInfo.systemUptime - pressed > 0.45, attempt < 4 { window.startOver(nil); continue }
                expect(window.review.changes == 0, "V and V: \(window.review.choices.on)")
                break
            }
            window.leave(.later)
        }

        // In a list with only some of the lines, the one that is lit up counts and not one that nobody sees.
        func unseen() async {
            let window = await ready()
            window.show(.looks)
            window.select(.line(5))
            window.playOrPause(nil)
            await until("it plays on into the next line") { window.screen.isPlaying && window.screen.seconds > begin(6, window) + 0.8 }
            expect(window.current == .line(5), "the list has only its own lines")
            press(window, 9, "v")
            expect(!window.review.isOn(5) && window.review.isOn(6), "the one that is lit up: \(window.review.choices.on)")
            window.leave(.later)
        }

        // The teaser is heard with the beginning of the video, and then it is over.
        func teaser() async {
            let window = await ready()
            window.select(.line(1))
            press(window, 17, "t")
            expect(window.review.opening == [3] && window.current == .line(1), "a line as the teaser")
            let stop = begin(0, window) + 2
            await until("it plays") { window.screen.isPlaying && !window.screen.isWaiting }
            await until("it is over: \(window.screen.seconds) of \(stop)") { !window.screen.isPlaying }
            expect(abs(window.screen.seconds - stop) < 0.4 && window.current == .line(1), "it stopped at \(window.screen.seconds), and was to at \(stop)")
            window.select(.teaser)
            press(window, right)
            expect(window.review.opening == [9] && window.review.changes == 0, "the arrows are for the teaser: \(window.review.opening)")
            window.quiet()
            // Heard in passing, V and Delete take it out, and it is not heard to its end.
            for (code, letter) in [(9, "v"), (delete, "")] as [(UInt16, String)] {
                window.select(.teaser)
                window.playOrPause(nil)
                await until("the teaser is heard") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > 0.4 }
                press(window, code, letter)
                expect(window.review.opening.isEmpty && window.review.choices.on == window.review.picks.on, "no teaser: \(window.review.opening)")
                await until("the video begins: \(window.screen.seconds)") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds < 1.5 }
                window.quiet()
                window.undoChange(nil)
            }
            window.leave(.later)
        }

        // An arrow that is pressed as a line ends is for that line.
        func late() async {
            let window = await ready()
            for attempt in 0..<5 {
                window.select(.line(0))
                window.playOrPause(nil)
                await until("the next line has begun") { window.screen.isPlaying && window.current == .line(1) }
                let began = ProcessInfo.processInfo.systemUptime
                press(window, right)
                window.quiet()
                if ProcessInfo.processInfo.systemUptime - began > 0.3, attempt < 4 { window.startOver(nil); continue }
                expect(window.review.choices.takes[0] == 0 && window.current == .line(0), "its other take: \(window.review.choices.takes)")
                break
            }
            // And so is a wish to hear it again.
            for attempt in 0..<5 {
                window.select(.line(1))
                window.playOrPause(nil)
                await until("the next line has begun") { window.screen.isPlaying && window.current == .line(2) }
                let began = ProcessInfo.processInfo.systemUptime
                press(window, 44, "/")
                if ProcessInfo.processInfo.systemUptime - began > 0.3, attempt < 4 { window.quiet(); continue }
                await until("it is heard again") { window.screen.isPlaying && !window.screen.isWaiting }
                expect(window.current == .line(1) && abs((window.screen.stop ?? 0) - end(1, window) - 1.2) < 0.01, "once more: \(String(describing: window.current)), to \(String(describing: window.screen.stop))")
                break
            }
            window.leave(.later)
        }

        // Whoever is quick: the last key counts, also when the film for the one before is still being put together or looked for.
        func quick() async {
            let window = await ready { ($0.unsure, $0.once) = ([3, 7], []) }
            func plays(to row: Int, _ what: String) async {
                let stop = end(row, window) + 1.2
                await until("\(what): it plays") { window.screen.isPlaying && !window.screen.isWaiting }
                await until("\(what): it is over, at \(window.screen.seconds) of \(stop)") { !window.screen.isPlaying }
                expect(window.current == .line(row) && abs(window.screen.seconds - stop) < 0.4, "\(what): it stopped at \(window.screen.seconds), and was to at \(stop)")
            }
            press(window, tab); press(window, tab)
            await plays(to: 5, "Tab and Tab")
            window.select(.line(2))
            press(window, 9, "v"); press(window, tab, "", .shift); press(window, tab, "", .shift); press(window, tab, "", .shift)
            await plays(to: 1, "V and three times back")
            // Stopped at once is stopped, whatever is still to come.
            press(window, 9, "v"); press(window, tab, "", .shift); press(window, 40, "k")
            try? await Task.sleep(nanoseconds: 700_000_000)
            expect(!window.screen.isPlaying, "K at once")
            window.leave(.later)
        }

        // A line that was put back and is taken out again. V and V are for it, and so is an arrow, though the next line has begun.
        func folded() async {
            let window = await ready { $0.keep = [2, 7, 9] }
            window.select(.gap(1))
            press(window, right)
            window.select(.line(4))
            press(window, 9, "v")
            window.select(.gap(1))
            press(window, left)
            for attempt in 0..<5 {
                window.select(.line(4))
                window.playOrPause(nil)
                await until("the line is heard") { window.screen.isPlaying && window.screen.seconds > begin(4, window) + 0.7 }
                press(window, 9, "v")
                expect(!window.review.isOn(4) && window.items.contains(.line(4)), "it stays where it was: \(told(window.items))")
                let pressed = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(nanoseconds: 260_000_000)
                press(window, 9, "v")
                window.quiet()
                if ProcessInfo.processInfo.systemUptime - pressed > 0.45, attempt < 4 { window.review.isOn(4) ? () : window.undoChange(nil); continue }
                expect(window.review.choices.on == [true, false, false, false, true, true, true, true], "and comes back: \(window.review.choices.on)")
                break
            }
            window.leave(.later)
            let other = await ready { $0.keep = [3, 4, 7, 9] }
            for attempt in 0..<5 {
                other.select(.gap(0))
                if !other.review.isOn(0) { press(other, 9, "v") }
                other.select(.line(0))
                other.playOrPause(nil)
                await until("the line is heard") { other.screen.isPlaying && other.screen.seconds > begin(0, other) + 0.7 }
                press(other, 9, "v")
                let take = other.review.choices.takes[0]
                await until("the next line has begun") { other.screen.isPlaying && !other.screen.isWaiting && other.current == .line(1) }
                let began = ProcessInfo.processInfo.systemUptime
                press(other, right)
                other.quiet()
                if ProcessInfo.processInfo.systemUptime - began > 0.3, attempt < 4 { other.startOver(nil); continue }
                expect(other.review.isOn(0) && other.review.choices.takes[0] != take && other.current == .line(0) && other.review.choices.takes[1] == 0, "the arrow is for the line that went: \(other.review.choices.takes) \(String(describing: other.current))")
                break
            }
            other.leave(.later)
        }

        // Two lines that say the same: the keys are for the one that is heard, and that one is lit up.
        func similar() async {
            let window = await ready(with: said(["This is the best screen I have ever seen on a phone.", "And the battery is fine.", "This is the best screen I have ever seen."]))
            press(window, tab)
            expect(window.review.places.map(\.kind) == [.twice] && window.current == .line(0), "the first one: \(window.review.places)")
            await until("the second one is heard: \(String(describing: window.current))", within: 16) { window.screen.isPlaying && window.current == .line(2) }
            expect(window.screen.seconds > begin(2, window) + 0.4, "it has begun: \(window.screen.seconds)")
            press(window, 9, "v")
            expect(window.review.choices.on == [true, true, false] && window.review.changes == 1, "V is for the second: \(window.review.choices.on)")
            press(window, 9, "v")
            expect(window.review.changes == 0, "and V again: \(window.review.choices.on)")
            // Once more from the first.
            press(window, 44, "/")
            await until("the first one is heard: \(String(describing: window.current))") { window.screen.isPlaying && window.screen.seconds > begin(0, window) + 0.8 && window.screen.seconds < end(0, window) }
            press(window, 17, "t")
            expect(window.review.opening == [1] && window.current == .line(0), "T is for the first: \(window.review.opening)")
            window.leave(.later)
        }

        // What was taken out is not heard again, also not backwards, and nobody hears it when it goes while it plays backwards.
        func backwardsAfter() async {
            let window = await ready(), table = find(ReviewTable.self, in: window.window.contentView!)!
            func tick(_ row: Int) { (window.tableView(table, viewFor: nil, row: window.items.firstIndex(of: .line(row))!) as? ReviewRowView)?.checked() }
            var heard = [ReviewList.Item]()
            func note() { if let now = window.current, heard.last != now { heard.append(now) } }
            window.select(.line(2))
            window.playOrPause(nil)
            await until("it plays") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > begin(2, window) + 0.4 }
            // The box of the line before. It is over, so nobody hears a break.
            tick(1)
            press(window, 38, "j")
            await until("back over the join: \(heard)") { note(); return heard.last == .line(0) }
            expect(heard == [.line(2), .line(0)] && window.screen.rate == -1, "without the line that went: \(heard) at \(window.screen.rate)")
            press(window, 37, "l")
            await until("and forwards: \(heard)") { note(); return heard.last == .line(2) }
            expect(heard == [.line(2), .line(0), .line(2)] && !window.review.isOn(1), "nor forwards: \(heard)")
            window.quiet()
            window.startOver(nil)
            heard = []
            window.select(.line(2))
            window.playOrPause(nil)
            await until("it plays again") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > begin(2, window) + 0.6 }
            press(window, 38, "j")
            tick(1)
            await until("back over the line that went meanwhile: \(heard)") { note(); return heard.last == .line(0) }
            expect(heard == [.line(2), .line(0)] && window.screen.rate == -1, "it is not heard: \(heard) at \(window.screen.rate)")
            window.leave(.later)
        }

        // Somebody presses Tab while the footage is still being opened: the place plays as soon as it is there, and nothing is ticked off before.
        func early() async {
            func opening() -> ReviewWindow { var cut = cut(); cut.job.files = files; let window = open(cut); window.open(); return window }
            var window = opening()
            press(window, tab); press(window, tab); press(window, tab)
            expect(window.looked.isEmpty && window.current == .line(4) && !window.screen.isPlaying, "nobody has heard it: \(window.looked) \(String(describing: window.current))")
            await until("it plays by itself") { window.screen.isPlaying && !window.screen.isWaiting }
            expect(window.current == .line(4) && window.looked.isEmpty && window.screen.stop != nil, "the first place: \(String(describing: window.current))")
            press(window, tab)
            expect(window.looked == [0] && window.current == .line(5), "heard, and on to the next one: \(window.looked)")
            window.leave(.later)
            // Not when somebody has gone on to another line meanwhile, or does not want to hear it any more.
            for work in [{ press($0, up) }, { press($0, 40, "k") }, { press($0, escape) }] as [(ReviewWindow) -> Void] {
                window = opening()
                press(window, space)
                work(window)
                await until("the footage opens") { window.isOpen }
                try? await Task.sleep(nanoseconds: 300_000_000)
                expect(!window.screen.isPlaying, "it stays quiet")
                window.leave(.later)
            }
        }

        // Tab and Return that are pressed as a line ends are for the place that line belongs to, and the next one is heard from its beginning.
        func ticking() async {
            for (code, named, next) in [(tab, [3, 4], .line(2)), (enter, [3], .line(4))] as [(UInt16, [Int], ReviewList.Item)] {
                let window = await ready { $0.careful = named.map { .init(ids: [$0], why: "a name \($0)") } }, own = window.review.places.firstIndex { $0.rows == [1] } ?? -1
                for attempt in 0..<5 {
                    window.select(.line(1))
                    window.playOrPause(nil)
                    await until("the next line has begun") { window.screen.isPlaying && window.current == .line(2) }
                    let began = ProcessInfo.processInfo.systemUptime
                    press(window, code)
                    if ProcessInfo.processInfo.systemUptime - began > 0.3, attempt < 4 { window.quiet(); continue }
                    expect(window.looked == [own] && window.current == next, "key \(code): \(window.looked), at \(String(describing: window.current))")
                    await until("the next place") { window.screen.isPlaying && !window.screen.isWaiting }
                    let first = window.review.run(with: [2, 4]).begins[next == .line(2) ? 2 : 4]!
                    expect(window.screen.seconds < first, "from a little before it: \(window.screen.seconds), it begins at \(first)")
                    break
                }
                window.leave(.later)
            }
        }

        // V and Delete while the glimpse is heard that somebody has just chosen are for that, and not for the line it comes from.
        func glimpse() async {
            let window = await ready()
            for (code, letter) in [(9, "v"), (delete, "")] as [(UInt16, String)] {
                window.select(.line(1))
                press(window, 17, "t")
                await until("the glimpse is heard") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > 0.4 }
                press(window, code, letter)
                expect(window.review.opening.isEmpty && window.review.isOn(1) && !window.screen.isPlaying && text(window).contains("No teaser   ⌘Z"), "no teaser: \(window.review.opening) \(window.review.choices.on)")
            }
            // Without one, the video begins with a breath that belongs to the first line.
            for attempt in 0..<5 {
                window.select(.teaser)
                window.playOrPause(nil)
                await until("the video begins") { window.screen.isPlaying && window.current == .line(0) }
                let began = ProcessInfo.processInfo.systemUptime
                press(window, 9, "v")
                window.quiet()
                if ProcessInfo.processInfo.systemUptime - began > 0.3, attempt < 4 { window.undoChange(nil); continue }
                expect(!window.review.isOn(0) && window.review.opening.isEmpty, "V is for the first line: \(window.review.opening) \(window.review.choices.on)")
                break
            }
            window.startOver(nil)
            window.select(.teaser)
            press(window, 44, "/")
            await until("the teaser once more") { window.screen.isPlaying && !window.screen.isWaiting }
            expect(abs((window.screen.stop ?? 0) - begin(0, window) - 2) < 0.01 && window.current == .teaser, "it stops after it: \(String(describing: window.screen.stop))")
            window.leave(.later)
        }

        // The pace that was set with L stays until somebody stops.
        func pace() async {
            let window = await ready(), button = find(NSButton.self, in: window.window.contentView!) { $0.title == "1×" }
            window.select(.line(0))
            window.playOrPause(nil)
            press(window, 37, "l"); press(window, 37, "l")
            await until("it plays") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > 0.5 }
            expect(window.screen.rate == 2 && button?.title == "2×", "twice as fast: \(window.screen.rate)")
            for (name, work) in [("V", { press(window, 9, "v") }), ("a line further on", { press(window, down) }), ("another take", { window.select(.line(0)); press(window, right) }), ("a place", { press(window, tab) }), ("a teaser", { window.select(.line(1)); press(window, 17, "t") })] as [(String, () -> Void)] {
                work()
                expect(button?.title == "2×", "\(name): \(button?.title ?? "")")
                // The film before that one goes on until the new one is there.
                try? await Task.sleep(nanoseconds: 400_000_000)
                await until("\(name): it plays on") { window.screen.isPlaying && !window.screen.isWaiting }
                expect(window.screen.rate == 2 && button?.title == "2×", "\(name): \(window.screen.rate), \(button?.title ?? "")")
            }
            button?.performClick(nil)
            expect(window.screen.rate == 1 && button?.title == "1×", "the button goes on from what it shows: \(window.screen.rate) \(button?.title ?? "")")
            press(window, 37, "l")
            press(window, 40, "k")
            window.playOrPause(nil)
            await until("it plays again") { window.screen.isPlaying && !window.screen.isWaiting }
            expect(window.screen.rate == 1, "after a stop: \(window.screen.rate)")
            window.leave(.later)
        }

        // The last line of the video goes while it is heard: there is nothing to wait for, and V brings it back.
        func nothing() async {
            let window = await ready { ($0.keep, $0.opening, $0.openings) = ([3], [], []) }
            window.select(.line(7))
            press(window, 9, "v")
            window.select(.line(1))
            window.playOrPause(nil)
            await until("it plays") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > 0.6 }
            press(window, 9, "v")
            expect(window.run.seconds == 0 && !window.screen.isPlaying, "nothing is left, and nothing plays")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            expect(!text(window).contains("Waiting for the drive…") && !window.screen.isWaiting, "and nothing is waited for: \(text(window))")
            press(window, 9, "v")
            window.playOrPause(nil)
            await until("and it plays again: \(window.review.choices.on)") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > 0.3 }
            window.leave(.later)
        }

        // Boxes, views and words that are looked for, while it plays.
        func meanwhile() async {
            let window = await ready(), table = find(ReviewTable.self, in: window.window.contentView!)!, search = find(NSSearchField.self, in: window.window.contentView!)!
            func tick(_ row: Int) { (window.tableView(table, viewFor: nil, row: window.items.firstIndex(of: .line(row))!) as? ReviewRowView)?.checked() }
            window.select(.line(1))
            window.playOrPause(nil)
            await until("it plays") { window.screen.isPlaying && window.screen.seconds > begin(1, window) + 0.5 }
            // The box of a line that is over. What is heard stays lit up, and V is for that.
            tick(0)
            expect(!window.review.isOn(0) && window.current == .line(1), "a box: \(String(describing: window.current))")
            press(window, 9, "v")
            expect(window.review.choices.on == [false, false, true, false, false, true, true, true], "V is for what is lit up: \(window.review.choices.on)")
            window.undoChange(nil); window.undoChange(nil)
            // Another view, and letters that are typed, do not make it jump.
            window.select(.line(1))
            window.playOrPause(nil)
            await until("it plays again") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > begin(1, window) + 0.4 }
            for (name, work) in [("another view", { window.show(.looks) }), ("a search", { search.stringValue = "light"; _ = search.sendAction(search.action, to: search.target) }), ("its end", { window.show(.video) })] as [(String, () -> Void)] {
                let at = window.screen.seconds, now = ProcessInfo.processInfo.systemUptime
                work()
                try? await Task.sleep(nanoseconds: 200_000_000)
                let gone = window.screen.seconds - at, time = ProcessInfo.processInfo.systemUptime - now
                expect(window.screen.isPlaying && gone >= 0 && gone < time + 0.3, "\(name): it went on for \(gone) s in \(time) s")
            }
            window.quiet()
            // The box of a line further on, while a place is heard: that is heard to its end.
            press(window, tab); press(window, tab)
            expect(window.current == .line(5), "at the second place")
            await until("a place plays") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > begin(5, window) + 0.4 }
            let stop = window.screen.stop, at = window.screen.seconds
            tick(6)
            expect(!window.review.isOn(6) && window.screen.isPlaying && window.screen.stop == stop && window.screen.seconds >= at, "a box further on: \(window.screen.seconds) after \(at), until \(String(describing: window.screen.stop))")
            await until("and it is over") { !window.screen.isPlaying }
            press(window, 9, "v")
            expect(!window.review.isOn(6) == false && window.review.isOn(5), "V is for the box that was clicked last: \(window.review.choices.on)")
            // The first of two that are listened to has gone: what comes in its place is worth hearing.
            window.leave(.later)
        }

        // A line that went is heard as if it were back. Stopped in the middle, it goes on from there, and to where it was to stop.
        func again() async {
            let window = await ready()
            press(window, tab)
            expect(window.current == .line(4) && !window.review.isOn(4), "at a line that went")
            await until("it is heard") { window.screen.isPlaying && !window.screen.isWaiting && window.screen.seconds > window.review.run(with: [4]).begins[4]! + 0.7 }
            let stop = window.screen.stop
            press(window, space)
            let at = window.screen.seconds
            expect(!window.screen.isPlaying, "stopped")
            press(window, space)
            expect(window.screen.isPlaying && window.screen.stop == stop && stop != nil && abs(window.screen.seconds - at) < 0.2, "on again from \(window.screen.seconds), it was at \(at), to \(String(describing: window.screen.stop))")
            await until("and it is over") { !window.screen.isPlaying }
            press(window, space)
            await until("once more from its beginning") { window.screen.isPlaying && window.screen.seconds < at }
            window.leave(.later)
        }

        // A place of two lines, and then somebody listens on.
        func onwards() async {
            let window = await ready { $0.careful = [.init(ids: [3, 4], why: "")] }
            press(window, tab)
            expect(window.review.places.first?.rows == [1, 2] && window.current == .line(1), "a place of two lines: \(window.review.places)")
            await until("the place is heard") { window.screen.isPlaying && window.screen.seconds > begin(2, window) }
            await until("the place is over") { !window.screen.isPlaying }
            window.playOrPause(nil)
            await until("on to another line: \(String(describing: window.current))", within: 15) { window.screen.isPlaying && window.current == .line(5) && window.screen.seconds > begin(5, window) + 0.8 }
            press(window, 9, "v")
            expect(window.review.choices.on == [true, true, true, false, false, false, true, true], "V is for what is heard now: \(window.review.choices.on)")
            window.leave(.later)
            // Several lines that somebody has selected by hand stay selected.
            let own = await ready()
            own.select(.line(1))
            own.select(.line(2), extending: true)
            own.playOrPause(nil)
            await until("the next line is heard") { own.screen.isPlaying && own.screen.seconds > begin(2, own) + 0.8 }
            press(own, 9, "v")
            expect(own.review.choices.on == [true, false, false, false, false, true, true, true], "both of them: \(own.review.choices.on)")
            own.leave(.later)
        }

        // Backwards, and forwards again.
        func back() async {
            let window = await ready()
            window.select(.line(5))
            press(window, tab)
            await until("a place plays") { window.screen.isPlaying && window.screen.seconds > begin(5, window) + 0.3 }
            press(window, 38, "j")
            await until("back into the line before: \(String(describing: window.current))") { window.current == .line(2) }
            expect(window.screen.rate == -1, "backwards")
            press(window, 40, "k")
            expect(!window.screen.isPlaying && window.current == .line(2), "and stop")
            window.leave(.later)
        }

        // The drive is to go. It lets go of everything. It stays after all, and everything is there again.
        func eject() async {
            let window = await ready()
            func tell(_ name: Notification.Name) { window.drivesChanged(Notification(name: name, userInfo: [NSWorkspace.volumeURLUserInfoKey: folder])) }
            let gone = "The drive with the footage is not connected. You can go on choosing meanwhile."
            window.playOrPause(nil)
            tell(NSWorkspace.willUnmountNotification)
            expect(!window.isOpen && !window.screen.isPlaying && text(window).contains(gone), "it lets go: \(text(window))")
            press(window, right)
            press(window, 9, "v")
            expect(text(window).contains(gone) && window.review.changes == 1, "it says so for as long as that is so, and one can go on choosing")
            await until("the drive stays after all") { window.isOpen && !text(window).contains(gone) }
            window.playOrPause(nil)
            await until("it plays") { window.screen.isPlaying && !window.screen.isWaiting }
            // Only one of several has gone.
            tell(NSWorkspace.willUnmountNotification)
            let began = ProcessInfo.processInfo.systemUptime
            tell(NSWorkspace.didUnmountNotification)
            await until("what is on the others") { window.isOpen }
            expect(ProcessInfo.processInfo.systemUptime - began < 1.5, "at once: \(ProcessInfo.processInfo.systemUptime - began)")
            window.drivesChanged(Notification(name: NSWorkspace.willUnmountNotification, userInfo: [NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: "/Volumes/Another")]))
            expect(window.isOpen, "a drive nobody needs")
            window.leave(.later)
        }
        ReviewWindow.ejects = 2
        async let parts: [Void] = [place(), twice(), unseen()], others: [Void] = [teaser(), late()], more: [Void] = [onwards(), folded()], rest: [Void] = [back(), eject()], last: [Void] = [quick(), again(), meanwhile()]
        async let new: [Void] = [similar(), glimpse()], newer: [Void] = [backwardsAfter(), early()], newest: [Void] = [ticking(), pace(), nothing()]
        _ = await (parts, others, more, rest, last)
        _ = await (new, newer, newest)
    }

    /// Nothing that was changed is lost on the way out.
    @MainActor static func leaving() async throws {
        let shelf = Shelf(), window = open(cut(), shelf)
        var ends = [ReviewWindow.End]()
        window.ended = { ends.append($0) }
        func wait(_ condition: () -> Bool) async throws { for _ in 0..<200 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) } }
        for _ in 0..<5 { press(window, 9, "v"); press(window, down) }
        // The drive is not there: the window stays, and the picks with it.
        window.missing = { _, _ in .footage([]) }
        window.makeProject(nil)
        try await wait { text(window).contains { $0.hasPrefix("Connect the drive") } }
        expect(ends.isEmpty && text(window).contains { $0.hasPrefix("Connect the drive with the footage first.") }, "not without the footage: \(text(window))")
        window.missing = { _, _ in .footage(["IMG_1", "IMG_3"]) }
        window.makeProject(nil)
        try await wait { text(window).contains { $0.contains("IMG_3") } }
        expect(ends.isEmpty && text(window).contains("Connect the drive with the files of IMG_1 and IMG_3 first, or take out what is from there."), "nor without a part of it: \(text(window))")
        // The drive was asleep when Make Project was pressed. An edit before the answer
        // comes back must not close the window and make a different project unchecked.
        do {
            let pending = open(cut(), Shelf())
            var made = false
            pending.ended = { _ in made = true }
            pending.missing = { _, _ in nil }
            let old = pending.review.choices
            pending.makeProject(nil)
            press(pending, 9, "v")
            try await wait { made || text(pending).contains { $0.contains("picks changed") } }
            expect(!made && pending.review.choices != old && text(pending).contains { $0.contains("picks changed") }, "changed picks cannot use the previous drive check")
            pending.leave(.later)
        }
        // What is asked for is only what is in the video.
        let asked = OSAllocatedUnfairLock(initialState: Set<Int>())
        window.missing = { _, pieces in asked.withLock { $0 = Set(pieces.map(\.recording)) }; return nil }
        window.makeProject(nil)
        window.makeProject(nil)
        try await wait { !ends.isEmpty }
        expect(ends == [.make] && shelf.last?.choices == window.review.choices && shelf.count >= 5, "the project is made of what is on the shelf: \(ends)")
        expect(asked.withLock { $0 } == Set(window.run.pieces.map(\.recording)), "its files are looked for: \(asked.withLock { $0 })")
        window.leave(.later)
        expect(ends == [.make], "it ends once")
        // With a full disk no project is made: it would be another one than the editor has seen. Closing it says so once.
        let full = Shelf(fails: true), stuck = open(cut(), full)
        ends = []
        stuck.ended = { ends.append($0) }
        press(stuck, 9, "v")
        stuck.makeProject(nil)
        try await wait { text(stuck).contains { $0.hasPrefix("No project was made") } }
        expect(ends.isEmpty, "not with changes that could not be saved: \(text(stuck))")
        stuck.leaveForLater(nil)
        expect(ends.isEmpty && text(stuck).contains { $0.contains("Press Later again to close anyway.") }, "once it says so: \(text(stuck))")
        stuck.leaveForLater(nil)
        expect(ends == [.unsaved], "but it can be closed, and nobody says that everything is kept: \(ends)")
        // The helper is gone, or the Mac is being shut down: there is nobody to ask.
        let last = open(cut(), full)
        ends = []
        last.ended = { ends.append($0) }
        last.leave(.later, isForced: true)
        expect(ends == [.unsaved], "closed in any case: \(ends)")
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
    static func film(_ name: String, _ size: CGSize, frames: Int, clip: Int, turn: CGAffineTransform = .identity, isSilent: Bool = false) async throws -> URL {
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
            for sample in 0..<1600 { samples.floatChannelData![0][sample] = isSilent ? 0 : Float(frame / 30 + 1) / 100 }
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
        // A clip that could not be listened to counts as one without sound, and is heard all the same.
        var deaf = shoot
        (deaf.recordings[0].isMute, deaf.recordings[1].isMute, deaf.recordings[1].asset.hasAudio) = (true, true, false)
        let still = try await levels(ReviewFilm.make(pieces, deaf, sources: [0: first, 1: second]), at: [0.5, 1.25, 2, 3], mixed: false)
        expect(abs(still[0] - 0.03) < 0.001 && still[1] == 0 && abs(still[3] - 0.08) < 0.001, "one that nobody could listen to, and one without sound: \(still)")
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

    /// Clips that somebody has moved, let fill the frame, or taken the picture off: they stand in the window as in the project.
    static func placed() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await film("set.mov", CGSize(width: 416, height: 240), frames: 150, clip: 1)
        guard let source = await ReviewFilm.Source.open(file) else { expect(false, "the film opens"); return }
        /// A film of one piece from its first to its last frame, with the clip set in this way from these seconds on.
        func made(_ settings: [(Double, EditSetting)], _ size: (Int, Int) = (1920, 1080)) -> ReviewFilm {
            var shoot = shoot([5])
            (shoot.width, shoot.height, shoot.recordings[0].settings) = (size.0, size.1, settings.map { ($0.0, $0.1) })
            return ReviewFilm.make([EditPiece(recording: 0, first: 0, end: 150, isOn: true, phrases: [])], shoot, sources: [0: source])
        }
        let plain = made([(0, EditSetting()), (2, EditSetting(volume: -6))])
        expect(plain.pictures == nil && plain.composition.tracks(withMediaType: .video).first?.segments.count == 1, "nothing is set but a volume: no composer, and one stretch of film")
        // Where it is to be, in the frame of the project, from the top left corner.
        for (setting, box, what) in [(EditSetting(fit: .fill), CGRect(x: 0, y: 0, width: 1920, height: 1080), "it fills the frame"), (EditSetting(fit: .unscaled), CGRect(x: 752, y: 420, width: 416, height: 240), "at its own size"),
                                     (EditSetting(placement: MixPlacement(x: 12.5, y: 0, width: 0.5, height: 0.5)), CGRect(x: 627, y: 270, width: 936, height: 540), "half as large, and to the right"),
                                     (EditSetting(placement: MixPlacement(x: -50, y: 30, width: 0.1, height: 0.1)), CGRect(x: 326.4, y: 162, width: 187.2, height: 108), "small, on the left at the top"),
                                     (EditSetting(placement: MixPlacement(x: 0, y: -10, width: 0.5, height: 0.25), fit: .fill), CGRect(x: 480, y: 509.5, width: 960, height: 277), "filling it, then flat, and lower")] {
            let film = made([(0, setting)]), seen = try await frames(film, at: [0.01, 2.01], in: box)
            expect(film.pictures?.renderSize == CGSize(width: 1920, height: 1080) && seen == [1000, 1060], "\(what): \(seen)")
            // Right above it and below it there is nothing.
            guard box.width < 1000 else { continue }
            let image = try await { () async throws -> CGImage in
                let generator = AVAssetImageGenerator(asset: film.composition)
                (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter, generator.videoComposition) = (.zero, .zero, film.pictures)
                return try await generator.image(at: CMTime(value: 1, timescale: 100)).image
            }()
            for y in [box.minY - 12, box.maxY + 12] { let beside = number(image, in: CGRect(x: box.minX, y: y - 2, width: box.width, height: 4)); expect(beside == 0, "\(what), and no larger: \(beside)") }
        }
        // An upright project of level clips, in 4K: they fill it from top to bottom, and what is to be seen of the thirteen bars are the five
        // in the middle.
        let tall = made([(0, EditSetting(fit: .fill))], (2160, 3840)), image = try await { () async throws -> CGImage in
            let generator = AVAssetImageGenerator(asset: tall.composition)
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter, generator.videoComposition) = (.zero, .zero, tall.pictures)
            return try await generator.image(at: CMTime(value: 201, timescale: 100)).image
        }()
        // Frame 60 of the first film is 1060, or 0010 00010 0100 in bars of 256 points each. The seventh is around the middle of the frame.
        let bar = 1920.0 * 416 / 240 / 13, five = (-2...2).map { place in number(image, in: CGRect(x: 540 + (Double(place) - 0.4) * bar, y: 100, width: bar * 0.8, height: 1700)) }
        expect(image.width == 1080 && image.height == 1920 && five.map { $0 == 0 ? "0" : $0 == 8191 ? "1" : "?" }.joined() == "00010", "in half its size: \(image.width) by \(image.height), \(five)")
        // One clip of three has no picture, and the one after it is moved.
        let mixed = made([(0, EditSetting()), (1, EditSetting(isUnseen: true)), (2, EditSetting(placement: MixPlacement(x: 0, y: 0, width: 0.5, height: 0.5)))]), whole = CGRect(x: 24, y: 0, width: 1872, height: 1080), half = CGRect(x: 492, y: 270, width: 936, height: 540)
        let first = try await frames(mixed, at: [0.01, 0.98, 1.01, 1.98], in: whole), last = try await frames(mixed, at: [2.01, 4.95], in: half)
        expect(first == [1000, 1029, 0, 0] && last == [1060, 1148], "with a picture, without, and moved: \(first) \(last)")
        expect(mixed.seconds == 5 && mixed.pictures?.instructions.count == 3, "three instructions: \(mixed.pictures?.instructions.count ?? 0)")
        let without = made([(0, EditSetting()), (1, EditSetting(isUnseen: true)), (2, EditSetting())])
        expect(without.pictures == nil && without.composition.tracks(withMediaType: .video).first?.segments.map(\.isEmpty) == [false, true, false], "taken off in the middle: \(without.composition.tracks(withMediaType: .video).first?.segments.map(\.isEmpty) ?? [])")
        let sound = try await levels(without, at: [0.5, 1.5, 2.5], mixed: false)
        expect(abs(sound[0] - 0.01) < 0.001 && abs(sound[1] - 0.02) < 0.001 && abs(sound[2] - 0.03) < 0.001, "and its sound goes on: \(sound)")
        let never = made([(0, EditSetting(isUnseen: true))])
        expect(!never.hasPicture && never.composition.tracks(withMediaType: .video).isEmpty, "never a picture")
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

extension EditReview {
    /// Whether an item is in the list of a window.
    @MainActor func isListed(_ window: ReviewWindow) -> (ReviewList.Item) -> Bool { { window.items.contains($0) } }
}

extension EditReviews.Cut {
    /// The same with other lines in it, in clips of these lengths.
    func with(_ phrases: [EditPhrase], keep: Set<Int>, in seconds: [Double] = [60]) -> Self {
        var other = self, decision = EditDecision()
        decision.keep = keep
        let shoot = ReviewWindowTests.shoot(seconds), review = EditReview(shoot, phrases: phrases, decided: decision, style: style)
        (other.review, other.thought.shoot, other.thought.phrases, other.thought.decision, other.seconds) = (review, shoot, phrases, decision, review.seconds)
        return other
    }
}
