import AppKit

/// Checks for what the editor can change in a cut before it becomes a project: which phrases are takes of one line, what the video is
/// with another take in it, and going back. Nothing is shown.
/// Run: tests/run.zsh review
@main struct EditReviewTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    static func main() throws {
        takes()
        usable()
        doubles()
        signs()
        spots()
        rows()
        homes()
        sentences()
        onePlaceEach()
        goingOn()
        firstLines()
        talks()
        order()
        acrossClips()
        quietBetween()
        inARow()
        once()
        sounds()
        shots()
        teaser()
        parts()
        goingBack()
        keeping()
        byChance()
        print(failures == 0 ? "All review checks passed." : "\(failures) review checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Footage

    /// A shoot at 30 frames a second, so many seconds in each recording.
    static func shoot(_ seconds: [Double], mute: Set<Int> = []) -> EditShoot {
        var shoot = EditShoot(frame: RationalTime(100, 3000), width: 1920, height: 1080)
        for (index, length) in seconds.enumerated() {
            let asset = EditAsset(identifier: "file-\(index)", name: "IMG_\(index + 1)", start: RationalTime(0, 1), length: RationalTime(Int64(length * 30), 30))
            shoot.recordings.append(.init(name: asset.name, asset: asset, media: MediaReference(identifier: asset.identifier), parts: [EditStretch(start: 0, end: length)], isMute: mute.contains(index)))
            shoot.seconds += length
        }
        return shoot
    }

    /// Lines one after another, each as long as it takes to say, with a second between them. An empty one is a noise of half a second.
    static func said(_ lines: [String], in recording: Int = 0, from first: Int = 1, at start: Double = 1, pause: Double = 1, until end: Double = 600) -> [EditPhrase] {
        var at = start, out = [EditPhrase]()
        for (place, text) in lines.enumerated() {
            let words = text.split(separator: " ").map(String.init), length = max(0.5, Double(words.count) * 0.3), from = at
            out.append(EditPhrase(id: first + place, recording: recording, stretch: EditStretch(start: at, end: at + length), words: words.enumerated().map { SpokenWord(text: $1, start: from + Double($0) * 0.3, end: from + Double($0 + 1) * 0.3) },
                                  before: place == 0 ? start : pause, after: pause, level: 0, peak: 0))
            at += length + pause
        }
        return out
    }

    static func decided(_ keep: [Int], _ change: (inout EditDecision) -> Void = { _ in }) -> EditDecision {
        var decision = EditDecision()
        decision.keep = Set(keep)
        change(&decision)
        return decision
    }

    /// Somebody stopped the camera in the middle of a sentence and went on with it in the next clip. Later they said it in one go, and then
    /// once more in two. It is one line, and as long as its two parts are together: from 50 s in one clip to 4 s in the next would be less
    /// than nothing.
    static func acrossClips() {
        let one = "This lamp is the best one for the money", other = "that I have ever used at home."
        let phrases = said([one], at: 50) + said([other, "\(one) \(other)", one, other, "It is the end."], in: 1, from: 2)
        let review = EditReview(shoot([53, 60]), phrases: phrases, decided: decided([1, 2, 6]), style: .tech)
        guard let row = review.place[1], review.rows[row].line.takes == [[1, 2], [3], [4, 5]], review.rows[row].home == 0 else { expect(false, "in two clips: \(told(review.rows.map(\.line)))"); return }
        // Nine words and seven words, the sixteen of them in one go, and both with a second between them.
        for (take, recording, second, seconds) in [(0, 0, 50, 4.8), (1, 1, 4.1, 4.8), (2, 1, 9.9, 5.8)] {
            let found = review.place(of: row, take: take)
            expect(found?.recording == recording && abs((found?.second ?? 0) - second) < 0.001 && abs((found?.seconds ?? 0) - seconds) < 0.001, "take \(take): \(String(describing: found))")
        }
        expect(abs(review.length(of: row) - 4.8) < 0.001 && abs(review.rows[row].stretch.length - 2.7) < 0.001, "how long the row is: \(review.length(of: row)) \(review.rows[row].stretch)")
    }

    /// The lines as they are grouped: the numbers of each take, and a star at the one that was picked.
    static func told(_ lines: [EditLine]) -> [String] {
        lines.map { line in line.takes.enumerated().map { ($0.offset == line.picked ? "*" : "") + $0.element.map(String.init).joined(separator: "+") }.joined(separator: " ") }
    }

    /// What is in the video, phrase by phrase.
    static func played(_ review: EditReview) -> [Int] { review.pieces().filter { $0.isOn && !$0.isOpening }.flatMap(\.phrases) }

    // MARK: Checks

    static func takes() {
        let tries = said(["So this phone came-", "So this phone came out in 2011.", "And it-", "And it has a built in controller.", "So this phone came out back in 2011.", "And it has a built in controller, which slides out.", "Let's turn it on."])
        expect(told(EditTakes.lines(tries, keep: [5, 6, 7])) == ["1 2 *5", "3 4 *6", "*7"], "two lines said again in turn: \(told(EditTakes.lines(tries, keep: [5, 6, 7])))")
        expect(told(EditTakes.lines(tries, keep: [2, 4, 7])) == ["1 *2 5", "3 *4 6", "*7"], "the first good ones stay: \(told(EditTakes.lines(tries, keep: [2, 4, 7])))")
        // One try in one breath, the good one with a pause in it.
        let parted = said(["I put the battery in the drawer and forgot about it for a week.", "I put the battery in the drawer", "and forgot about it for a week."])
        expect(told(EditTakes.lines(parted, keep: [2, 3])) == ["1 *2+3"], "a take of two phrases: \(told(EditTakes.lines(parted, keep: [2, 3])))")
        // The other way round: the try had the pause.
        expect(told(EditTakes.lines(said(["I put the battery in the drawer", "and forgot about it for a week.", "I put the battery in the drawer and forgot about it for a week."]), keep: [3])) == ["1+2 *3"], "a try of two phrases")
        // Never said well: the last one stands for it.
        let lost = EditTakes.lines(said(["The camera is on the back.", "Maybe we should charge it-", "Maybe we should charge it first.", "Look at that screen."]), keep: [1, 4])
        expect(told(lost) == ["*1", "2 3", "*4"], "a line that went: \(told(lost))")
        // Not the same line: the same few common words, and an echo.
        let alike = EditTakes.lines(said(["Okay.", "That is a nice phone.", "Okay.", "Now the settings of the camera are gone.", "The sound of the speaker is bad."]), keep: [2, 4, 5])
        expect(alike.allSatisfy { $0.takes.count == 1 }, "nothing said twice: \(told(alike))")
        // The wording drifts from try to try, and each is found through the next.
        let drift = EditTakes.lines(said(["We could put it on the internet and try.", "I mean, we could put it on the internet", "I mean, we could just connect it to the internet and see.", "I mean, why don't we connect it to the internet and see?"]), keep: [4])
        expect(told(drift) == ["1 2 3 *4"] || told(drift) == ["1 2 *4 3"], "the wording drifts: \(told(drift))")
        // Out with friends, sayings come again and are not takes.
        let friends = said(["All right, let's go.", "Where is the car?", "All right, let's go, we have to get there.", "I had six.", "Had what?"])
        expect(EditTakes.lines(friends, keep: [1, 3], .vlog).allSatisfy { $0.takes.count == 1 }, "friends: \(told(EditTakes.lines(friends, keep: [1, 3], .vlog)))")
        expect(EditTakes.lines([], keep: []).isEmpty, "nothing at all")
        // Every phrase is in exactly one take.
        for lines in [EditTakes.lines(tries, keep: [5, 6, 7]), drift, lost] { let ids = lines.flatMap(\.ids); expect(Set(ids).count == ids.count, "each once: \(ids)") }
    }

    /// What can be put in the place of the one that was picked, and what is only a try that was given up.
    static func usable() {
        let phrases = said(["Today we put the battery into this-", "Today we put the big battery into this old phone,", "So make sure", "Today, a battery.", "Today we put the battery into this old phone."])
        let line = EditLine(takes: [[1], [2], [3], [4], [5]], picked: 4)
        expect(EditTakes.usable([line], phrases) == [[1, 4]], "a whole one without a full stop, and the one that was picked: \(EditTakes.usable([line], phrases))")
        expect(EditTakes.usable([EditLine(takes: [[1], [2]], picked: nil), EditLine(takes: [[3]], picked: nil)], phrases) == [[1], [0]], "of a line that went the last one stands for it")
        // Half of it, but said to the end.
        let short = said(["We take the battery out and it still has a third of its charge.", "We take the battery out and it still has."], pause: 2)
        expect(EditTakes.usable([EditLine(takes: [[1], [2]], picked: 0)], short) == [[0, 1]], "a shorter one that comes to its end: \(EditTakes.usable([EditLine(takes: [[1], [2]], picked: 0)], short))")
    }

    /// A recognizer writes a lone "&" now and then. There is no letter in it, and nothing to compare.
    static func signs() {
        for lines in [["&", "This is the lamp."], ["This is the lamp.", "&"], ["&", "…", "?"], ["&"]] {
            let phrases = said(lines), found = EditTakes.lines(phrases, keep: [phrases.count])
            expect(found.flatMap(\.ids).sorted() == phrases.map(\.id), "\(lines): \(told(found))")
            let review = EditReview(shoot([30]), phrases: phrases, decided: decided([phrases.count]), style: .tech)
            expect(played(review) == [phrases.count], "\(lines) in the video: \(played(review))")
        }
    }

    /// Where somebody is in a project is a file and a moment of it. That leads to a line, also when it was another take of it.
    static func spots() {
        let phrases = said(["Here is the camera of this thing.", "Uh.", "And now for the price."], pause: 2) + said(["Here is the camera of this thing.", "Goodbye, my friends."], in: 1, from: 4, pause: 30)
        let review = EditReview(shoot([30, 60, 10, 8], mute: [2]), phrases: phrases, decided: decided([3, 4, 5]), style: .tech)
        func row(_ file: Int, _ second: Double) -> Int? { review.row(at: .init(media: "file-\(file)", second: second)) }
        expect(row(0, 1.2) == review.place[4] && review.place[4] == review.place[1] && row(1, 2) == review.place[4], "another take of a line that is in: \(String(describing: row(0, 1.2)))")
        expect(row(0, 0) == review.place[1] && row(0, phrases[2].stretch.end + 0.1) == review.place[3] && row(0, phrases[1].stretch.start + 0.1) == review.place[2], "beside a line, in the tail of its piece, and in one that went")
        let shot = review.rows.indices.first { review.rows[$0].kind == .shot && review.rows[$0].recording == 1 }
        expect(shot != nil && row(1, phrases[3].stretch.end + 12) == shot && row(1, phrases[3].stretch.end - 0.1) == review.place[4], "where nobody speaks, and the word before it: \(String(describing: row(1, phrases[3].stretch.end + 12)))")
        expect(row(2, 5).map { review.rows[$0].kind } == .mute && row(3, 1).map { review.rows[$0].recording } == 3 && row(9, 1) == nil, "a clip without sound, one without words, and none of these files")
    }

    static func doubles() {
        let twice = said(["This is the best screen I have ever seen on a phone.", "And the battery is fine.", "This is the best screen I have ever seen."])
        let found = EditTakes.doubles(twice, keep: [1, 2, 3], .tech)
        expect(found.count == 1 && found.first.map { $0 == (1, 3) } == true, "the same said twice in the video: \(found)")
        expect(EditTakes.doubles(twice, keep: [1, 2], .tech).isEmpty && EditTakes.doubles(twice, keep: [1, 2, 3], .vlog).isEmpty, "only where both stay, and at the desk")
        let review = EditReview(shoot([60]), phrases: twice, decided: decided([1, 2, 3]), style: .tech)
        expect(review.places == [.init(kind: .twice, rows: [0, 2])], "one place with both: \(review.places)")
    }

    static func rows() {
        let phrases = said(["This is the lamp-", "This is the lamp.", "", "It costs forty dollars.", "Call me on five five five.", "I would never buy it."]) // 3 is a noise
        let review = EditReview(shoot([60, 20, 12], mute: [1]), phrases: phrases + said([""], in: 2, from: 7), decided: decided([2, 3, 4, 5]) { decision in
            decision.once = [.init(ids: [6], why: "an opinion")]
            decision.unsure = [4, 6]
            decision.careful = [.init(ids: [5], why: "a phone number")]
        }, style: .tech)
        expect(review.rows.map(\.kind) == [.line, .noise, .line, .line, .line, .shot, .mute, .shot], "what there is: \(review.rows.map(\.kind))")
        expect(review.rows.map(\.line.picked) == [1, 0, 0, 0, nil, nil, nil, nil] && review.choices.on == [true, true, true, true, false, false, true, false], "what is in the video: \(review.choices.on)")
        expect(review.places == [.init(kind: .close, rows: [2]), .init(kind: .personal("a phone number"), rows: [3]), .init(kind: .once("an opinion"), rows: [4])], "places worth a look: \(review.places)")
        expect(review.words(0) == "This is the lamp." && review.words(0, take: 0) == "This is the lamp-" && review.words(1) == "" && review.words(4) == "I would never buy it.", "their words")
        expect(review.rows[0].usable == [1] && review.matters[4] && !review.matters[1] && !review.matters[5], "one broke off: \(review.rows[0].usable)")
        expect(review.rows.map(\.isWordless) == [false, false, false, false, false, false, true, true] && review.rows[5].stretch.end == 60 && review.rows[7].recording == 2 && review.rows[7].stretch.length == 12, "shots without a word: \(review.rows[5].stretch) \(review.rows[7].stretch)")
        // Untouched, it is what was decided.
        let plain = EditPlanner.pieces(review.shoot, phrases: review.phrases, decision: review.decided, rhythm: .of(.tech), leaveCuts: true)
        expect(review.pieces(leaveCuts: true) == plain && review.changes == 0, "nothing changed: \(review.pieces(leaveCuts: true).count) pieces and \(plain.count)")
        // Close calls and lost lines that belong together are one place each.
        let long = said(["The phone is old and tired.", "The screen has a scratch on it.", "Where did I put the cable now?", "The keys are made of rubber.", "My hands are cold in here today."])
        let joined = EditReview(shoot([60]), phrases: long, decided: decided([1, 2, 4]) { $0.unsure = [1, 2, 4]; $0.once = [.init(ids: [3, 5], why: "")] }, style: .tech)
        expect(joined.places == [.init(kind: .close, rows: [0, 1, 3]), .init(kind: .once(""), rows: [2, 4])], "joined: \(joined.places)")
    }

    /// Out with friends a row is a stretch of talk and not a phrase.
    static func talks() {
        let lines = (1...12).map { "This is number \($0) of the things we say." } // each 2.7 seconds and a pause
        var phrases = said(lines, pause: 0.5)
        // Before the seventh there is a longer pause. It still is part of the talk.
        for index in 6..<12 { phrases[index].stretch = EditStretch(start: phrases[index].stretch.start + 0.7, end: phrases[index].stretch.end + 0.7) }
        let review = EditReview(shoot([60]), phrases: phrases, decided: decided([1, 2, 3, 4, 5, 6, 7, 8, 11, 12]), style: .vlog)
        let talks = review.rows.filter { $0.kind == .line }.map { $0.line.ids }
        expect(talks.joined().sorted() == Array(1...12) && talks.contains([9, 10]) && talks.contains([11, 12]), "what stays and what goes are apart: \(talks)")
        expect(talks.contains([7, 8]) && review.rows.allSatisfy { $0.kind != .line || $0.stretch.length <= EditReview.talk }, "parted at the widest pause: \(talks)")
        expect(review.rows.filter { $0.kind == .line }.allSatisfy { $0.usable == [0] }, "nothing to choose from")
        let plain = EditPlanner.pieces(review.shoot, phrases: phrases, decision: review.decided, rhythm: .of(.vlog))
        expect(review.pieces() == plain, "untouched, it is what was decided")
        // An exchange that was named is a row of its own, and comes back without what went beside it.
        let few = said((1...6).map { "We say \($0) more." }, pause: 0.5)
        var named = EditReview(shoot([30]), phrases: few, decided: decided([1]) { $0.once = [.init(ids: [3, 4], why: "a story")] }, style: .vlog)
        expect(named.rows.filter { $0.kind == .line }.map { $0.line.ids } == [[1], [2], [3, 4], [5, 6]], "a named exchange: \(named.rows.map { $0.line.ids })")
        named.set(named.places[0].rows, isOn: true)
        expect(played(named) == [1, 3, 4], "and it alone comes back: \(played(named))")
        // Several private things in one row are one place, and each is said there, once.
        func reasons(_ cuts: [EditDecision.Cut]) -> [EditReview.Place] { EditReview(shoot([30]), phrases: few, decided: decided(Array(1...6)) { $0.careful = cuts }, style: .vlog).places }
        let several = reasons([.init(ids: [2], why: "A name."), .init(ids: [4], why: "an address"), .init(ids: [5], why: "an address")])
        expect(several == [.init(kind: .personal("A name; an address"), rows: [0])], "two private things in a row: \(several)")
        expect(reasons([.init(ids: [2], why: ""), .init(ids: [4], why: "an address")]) == [.init(kind: .personal("an address"), rows: [0])], "one of them without a reason: \(reasons([.init(ids: [2], why: ""), .init(ids: [4], why: "an address")]))")
        expect(reasons([.init(ids: [2], why: "a name"), .init(ids: [4], why: "")]) == [.init(kind: .personal("a name"), rows: [0])], "or the other: \(reasons([.init(ids: [2], why: "a name"), .init(ids: [4], why: "")]))")
    }

    /// Of a line that went the last good take stands for it, also when a few words were said again after it.
    static func homes() {
        let phrases = said(["The battery lasts for two days.", "The battery lasts for two whole days.", "The battery lasts-"]) + said(["Now the camera, which is really good."], in: 1, from: 4)
        let review = EditReview(shoot([12, 12]), phrases: phrases, decided: decided([4]), style: .tech)
        expect(review.rows.map(\.line.takes) == [[[1], [2], [3]], [[4]]] && review.rows[0].home == 1 && review.words(0) == "The battery lasts for two whole days.", "the one that came to something: \(review.rows[0])")
        expect(review.rows[0].usable == [0, 1] && review.matters[0] && !review.isOn(0), "and it is a line that somebody may miss: \(review.rows[0].usable)")
        var back = review
        back.set([0], isOn: true)
        expect(played(back) == [2, 4], "it comes back with that one: \(played(back))")
        back.choose(0, for: 0)
        expect(played(back) == [1, 4], "or with another one: \(played(back))")
        // With nothing but scraps it is the last one.
        let scraps = EditReview(shoot([20]), phrases: said(["So the-", "So the-"]), decided: decided([]), style: .tech)
        expect(scraps.rows.first.map { $0.home == $0.line.takes.count - 1 } == true && !scraps.matters[0], "scraps: \(scraps.rows.map(\.line.takes))")
    }

    /// A sentence with a pause in it is one line. What broke off, what was said again and what went for another reason is not.
    static func sentences() {
        func rows(_ lines: [String], _ keep: [Int], pause: Double = 0.5, _ change: (inout EditDecision) -> Void = { _ in }) -> [[[Int]]] {
            EditReview(shoot([100]), phrases: said(lines, pause: pause), decided: decided(keep, change), style: .tech).rows.filter { $0.kind == .line }.map(\.line.takes)
        }
        let parted = ["This one has the", "i5", "and the other one an i7.", "Both are quiet."]
        expect(rows(parted, [1, 2, 3, 4]) == [[[1, 2, 3]], [[4]]], "one sentence: \(rows(parted, [1, 2, 3, 4]))")
        expect(rows(parted, [1, 2, 3, 4], pause: 2) == [[[1]], [[2]], [[3]], [[4]]], "with long pauses it is several: \(rows(parted, [1, 2, 3, 4], pause: 2))")
        expect(rows(parted, [1, 3, 4]) == [[[1]], [[2], [3]], [[4]]], "of which one went: \(rows(parted, [1, 3, 4]))")
        expect(rows(["This one has the-", "and the other one an i7."], [1, 2]) == [[[1]], [[2]]], "one that broke off: \(rows(["This one has the-", "and the other one an i7."], [1, 2]))")
        let named = rows(["I will tell you", "a story about my uncle", "and his boat in Denmark."], [], { $0.once = [.init(ids: [1, 2], why: "a story")] })
        expect(named == [[[1, 2]], [[3]]], "what was named stays apart: \(named)")
        let long = rows((0..<12).map { "word\($0) and three\($0) more\($0) of\($0) them\($0) here\($0)" }, Array(1...12))
        expect(long.count >= 2 && long.joined().joined().sorted() == Array(1...12) && long.allSatisfy { $0[0].count <= 8 }, "no longer than a quarter of a minute: \(long)")
    }

    /// Nobody is asked about a line two times.
    static func onePlaceEach() {
        let phrases = said(["Call me on five five five one two three.", "The box says studio sound.", "It is a very good box for the money.", "It is a very good box for the money, really.", "Nobody needs to know this at all."])
        let review = EditReview(shoot([30]), phrases: phrases, decided: decided([1, 2, 3, 4]) { ($0.unsure, $0.careful, $0.once) = ([1, 2, 3], [.init(ids: [1], why: "a phone number")], [.init(ids: [5, 2], why: "nobody asked")]) }, style: .tech)
        expect(review.places == [.init(kind: .personal("a phone number"), rows: [0]), .init(kind: .close, rows: [1]), .init(kind: .twice, rows: [2, 3]), .init(kind: .once("nobody asked"), rows: [4])], "each line at one place: \(review.places)")
        let rows = review.places.flatMap(\.rows)
        expect(Set(rows).count == rows.count, "no line at two")
    }

    /// Whether what is being played can go on after a change.
    static func goingOn() {
        let phrases = said(["This is the lamp.", "It costs forty dollars.", "I like it a lot.", "And that is it for today."], pause: 2)
        var review = EditReview(shoot([30]), phrases: phrases, decided: decided([1, 2, 3, 4]), style: .tech)
        let before = review.run(), fps = 30.0
        func ends(_ row: Int) -> Double { before.ends[row] ?? 0 }
        review.set([1], isOn: false)
        let after = review.run()
        expect(after.ends(like: before, from: ends(1) + 0.2, fps: fps), "the line is over, and what comes is the same")
        expect(!after.ends(like: before, from: ends(1) - 0.3, fps: fps) && !after.ends(like: before, from: 0, fps: fps), "it is still being heard, or still to come")
        expect(before.ends(like: before, from: 0, fps: fps) && before.ends(like: before, from: 1000, fps: fps), "nothing has changed, or it is over")
        review.undo()
        review.set([3], isOn: false)
        expect(!review.run().ends(like: before, from: ends(1), fps: fps), "a later one went")
        // In the middle of a piece: two lines without a cut between them, of which the first one went.
        let near = said(["This is the lamp.", "It costs forty dollars.", "I like it a lot."], pause: 0.5)
        var joined = EditReview(shoot([30]), phrases: near, decided: decided([1, 2, 3]), style: .tech)
        let whole = joined.run()
        joined.set([0], isOn: false)
        expect(whole.pieces.count == 1 && joined.run().ends(like: whole, from: (whole.ends[1] ?? 0) - 0.4, fps: fps), "the rest of a piece: \(whole.pieces.count)")
        joined.pause(.short)
        expect(!joined.run().ends(like: whole, from: (whole.ends[1] ?? 0) - 0.4, fps: fps), "with other pauses it is another one")
    }

    /// Every stretch begins with a line that says something, and a few words are no cut that anybody misses.
    static func firstLines() {
        func phrase(_ id: Int, _ text: String, _ start: Double, _ end: Double, in recording: Int = 0) -> EditPhrase {
            EditPhrase(id: id, recording: recording, stretch: EditStretch(start: start, end: end), words: text.split(separator: " ").map { SpokenWord(text: String($0), start: start, end: end) }, before: 1, after: 1, level: 0, peak: 0)
        }
        let phrases = [phrase(1, "Ooh!", 1, 1.5), phrase(2, "", 1.7, 1.9), phrase(3, "This is the lamp I bought.", 5, 7), phrase(4, "Nice.", 8, 8.6), phrase(5, "God.", 30, 30.7), phrase(6, "Is it any good at all?", 31, 33), phrase(7, "Yes.", 50, 50.5),
                       phrase(8, "Alright then.", 0.5, 1.4, in: 1), phrase(9, "So.", 1, 1.6, in: 2), phrase(10, "Wow.", 1, 1.6, in: 3)]
        var decision = decided(Array(1...10)) { ($0.opening, $0.openings, $0.hold, $0.unsure) = ([9], [5, 3], [10: 4], [1, 3]) }
        decision.beginWithLines(phrases)
        expect(decision.keep == [3, 4, 6, 7, 8, 9, 10], "a scrap at the beginning of a clip goes, with its breath, and one after a long gap: \(decision.keep.sorted())")
        expect(decision.openings == [3] && decision.unsure == [3], "and nothing names it any more: \(decision.openings) \(decision.unsure)")
        // A breath that lies beside a line that stays goes with that one.
        let close = [phrase(1, "Ooh!", 1, 1.5), phrase(2, "", 1.7, 1.9), phrase(3, "This is the lamp I bought.", 2.1, 4)]
        var beside = decided([1, 2, 3])
        beside.beginWithLines(close)
        expect(beside.keep == [2, 3], "a breath between the two stays: \(beside.keep.sorted())")
        var once = decided([3]) { $0.once = [.init(ids: [4], why: "a word"), .init(ids: [6], why: "a question"), .init(ids: [], why: "a clip")] }
        once.tidy(phrases)
        expect(once.once.map(\.ids) == [[6], []], "a word alone is nothing to look over: \(once.once)")
    }

    /// A single phrase of a row.
    static func parts() {
        let phrases = said(["You said left.", "I said right.", "", "Now we are at a car wash.", "What do we do now, everybody?"], pause: 0.5)
        var review = EditReview(shoot([40]), phrases: phrases, decided: decided([1, 2, 3, 4, 5]) { $0.opening = [4] }, style: .vlog)
        expect(review.rows.first?.line.takes == [[1, 2, 3, 4, 5]], "with the noise in it: \(review.rows.map(\.line.takes))")
        review.set(phrase: 2, isOn: false)
        expect(played(review) == [1, 4, 5] && review.isOn(0) && review.isChanged(0) && review.changes == 1, "one phrase less, and the laugh after it: \(played(review))")
        review.set(phrase: 2, isOn: true)
        expect(played(review) == [1, 2, 3, 4, 5] && review.changes == 0, "and there again: \(played(review)) \(review.changes)")
        review.set(phrase: 4, isOn: false)
        expect(review.opening.isEmpty && !review.pieces().contains(where: \.isOpening), "the teaser was that phrase")
        for id in [1, 2, 3, 5] { review.set(phrase: id, isOn: false) }
        expect(!review.isOn(0) && review.choices.without.isEmpty && review.pieces().isEmpty, "without any of them the row is out")
        review.set(phrase: 5, isOn: true)
        expect(played(review) == [5] && review.isOn(0), "one phrase of a row that was out: \(played(review))")
        review.set([0], isOn: false)
        review.set([0], isOn: true)
        expect(played(review) == [5], "V and V again, and a row is as it was: \(played(review))")
        // All of them again, one by one: the laugh is back with its line, and nothing is different from the picks.
        for id in [1, 2, 4] { review.set(phrase: id, isOn: true) }
        expect(played(review) == [1, 2, 3, 4, 5] && review.changes == 0 && review.opening == [4], "all of it: \(played(review)), \(review.changes) changes, \(review.opening)")
        // A laugh at the beginning goes with what comes.
        let begins = said(["", "You said left.", "I said right."], pause: 0.5)
        var first = EditReview(shoot([40]), phrases: begins, decided: decided([1, 2, 3]), style: .vlog)
        first.set(phrase: 2, isOn: false)
        expect(first.rows[0].line.takes == [[1, 2, 3]] && played(first) == [3], "with its line: \(first.rows.map(\.line.takes)) \(played(first))")
        first.set(phrase: 3, isOn: false)
        expect(!first.isOn(0) && first.pieces().isEmpty, "and none of it alone")
        // A part that was left out of a take nobody uses any more is no change.
        let takes = said(["We took it to the lake,", "and it still works.", "We took it to the lake, and it still works."], pause: 0.5)
        var other = EditReview(shoot([60]), phrases: takes, decided: decided([3]) { $0.unsure = [3] }, style: .tech)
        expect(other.rows[0].line.takes == [[1, 2], [3]], "one line with two takes: \(other.rows.map(\.line.takes))")
        other.set(phrase: 2, isOn: false)
        expect(played(other) == [3] && other.changes == 0, "a part of a take that is not in the video: \(played(other))")
        other.choose(0, for: 0)
        other.set(phrase: 2, isOn: false)
        expect(played(other) == [1] && other.changes == 1, "a part of the other take: \(played(other))")
        other.choose(1, for: 0)
        expect(played(other) == [3] && other.changes == 0 && other.decision.byHand.isEmpty, "back at the picked one: \(played(other)), \(other.changes) changes")
    }

    /// Two lines, both said twice, one after the other: A B A B. The video has the second of each.
    static func order() {
        let lines = ["Here is the first thing about this phone.", "The battery lasts for two whole days.", "Here is the first thing about this phone.", "The battery lasts for two whole days.", "Bye everybody, see you next week."]
        let phrases = said(lines, pause: 0.5), shoot = shoot([60])
        var review = EditReview(shoot, phrases: phrases, decided: decided([3, 4, 5]), style: .tech)
        expect(review.rows.prefix(3).map { $0.line.takes } == [[[1], [3]], [[2], [4]], [[5]]] && played(review) == [3, 4, 5], "as picked: \(played(review))")
        // The first take of the second line. It was shot before the line it comes after.
        review.choose(0, for: 1)
        expect(played(review) == [3, 2, 5], "B from the first round: \(played(review))")
        expect(review.pieces().map(\.isOn) == [true, true, true] && review.pieces()[1].spot == .init(recording: 0, frame: shoot.place(of: phrases[3].stretch.start, in: 0)), "where it stands: \(review.pieces().map(\.spot))")
        // The first take of the first line as well: both from the first round, in one go, and nothing has to be moved.
        review.choose(0, for: 0)
        expect(played(review) == [1, 2, 5] && review.pieces().count == 2 && review.pieces().allSatisfy { $0.stands == nil }, "all of the first round: \(review.pieces().map(\.phrases))")
        review.choose(1, for: 1)
        expect(played(review) == [1, 4, 5], "A from the first round, B from the second: \(played(review))")
        // The first take of a line that is the last one in the video: the picture runs on after it, and not after what was shot last.
        let end = said(["See you next week, everybody.", "This is the lamp I bought.", "See you next week, everybody."], pause: 5), last = EditReview(self.shoot([60]), phrases: end, decided: decided([2, 3]), style: .tech)
        var other = last
        other.choose(0, for: other.place[3]!)
        let pieces = other.pieces(), before = last.pieces()
        expect(played(other) == [2, 1] && pieces[1].frames > 100 + Int(end[0].stretch.length * 30) && pieces[0].frames < Int(end[1].stretch.length * 30) + 10 && before[1].frames == pieces[1].frames, "the end of the video: \(pieces.map(\.frames)) \(before.map(\.frames))")
        // What goes is left in the timeline once, and what is in the video elsewhere is not.
        var left = EditReview(shoot, phrases: phrases, decided: decided([3, 4, 5]), style: .tech)
        left.choose(0, for: 1)
        let all = left.pieces(leaveCuts: true)
        expect(all.filter { !$0.isOn }.flatMap(\.phrases) == [1, 4] && all.filter(\.isOn).flatMap(\.phrases) == [3, 2, 5], "switched off: \(all.map { "\($0.isOn ? "" : "-")\($0.phrases)" })")
        expect(all.map(\.spot) == all.map(\.spot).sorted(), "in the order of their places")
        // Across recordings: the line was done again in the next clip, and the first one is better after all.
        let two = said(["Here is the camera of this thing.", "And now for the price."]) + said(["Here is the camera of this thing.", "Goodbye, my friends."], in: 1, from: 3)
        var across = EditReview(self.shoot([30, 30]), phrases: two, decided: decided([2, 3, 4]), style: .tech)
        across.choose(0, for: across.place[3]!)
        expect(played(across) == [2, 1, 4], "from another clip: \(played(across))")
        let report = EditReport(project: "P", name: "N", event: "E", style: .tech, mind: "Claude", shoot: across.shoot, phrases: two, decision: across.decision, pieces: across.pieces())
        let places = [2, 1, 4].map { id in report.place(of: two[id - 1]) }
        expect(places == places.sorted() && Set(places).count == 3, "the report follows: \(places)")
    }

    /// Another take stands where the picked one was, also when only things without words were shot between the two: a clip without sound, a
    /// shot that was put in, a laugh.
    static func quietBetween() {
        let line = "Here is the camera of this thing."
        /// The pieces in words: the recording of each, or the phrases in it.
        func told(_ review: EditReview) -> [String] { review.pieces().map { $0.phrases.isEmpty ? "clip \($0.recording)" : $0.phrases.map(String.init).joined(separator: "+") } }
        // A silent clip.
        let across = said([line]) + said([line, "Goodbye, my friends."], in: 2, from: 2)
        var review = EditReview(shoot([10, 5, 20], mute: [1]), phrases: across, decided: decided([2, 3]), style: .tech)
        expect(told(review) == ["clip 1", "2", "3"] || told(review) == ["clip 1", "2+3"], "as picked: \(told(review))")
        review.choose(0, for: review.place[2]!)
        expect(told(review) == ["clip 1", "1", "3"], "after the clip without sound: \(told(review))")
        // Without that clip it is where it belongs as it is.
        review.set([review.rows.indices.first { review.rows[$0].kind == .mute }!], isOn: false)
        expect(told(review) == ["1", "3"] && review.pieces().allSatisfy { $0.stands == nil }, "nothing between them: \(told(review))")
        // A shot in which nobody speaks, put in by hand.
        let apart = said([line, line, "Goodbye, my friends."], pause: 25)
        review = EditReview(shoot([100]), phrases: apart, decided: decided([2, 3]), style: .tech)
        let shot = review.rows.indices.first { review.rows[$0].kind == .shot && review.rows[$0].stretch.start < apart[1].stretch.start }!
        review.choose(0, for: review.place[2]!)
        expect(told(review) == ["1", "3"] && review.pieces().allSatisfy { $0.stands == nil }, "nothing between them: \(told(review))")
        review.set([shot], isOn: true)
        expect(told(review) == ["clip 0", "1", "3"], "after the shot: \(told(review))")
        // A laugh that was picked.
        let laugh = said([line, "", line, "Goodbye, my friends."], pause: 3)
        review = EditReview(shoot([60]), phrases: laugh, decided: decided([2, 3, 4]), style: .tech)
        review.choose(0, for: review.place[3]!)
        expect(played(review) == [2, 1, 4], "after the laugh: \(played(review))")
        // Two lines in one breath, and each was said again in a clip of its own. What was shot between those two stays between them.
        let price = "It costs forty dollars in the store.", rounds = said([line, price], pause: 0.5) + said([line], in: 2, from: 3) + said([price, "Goodbye, my friends."], in: 4, from: 4)
        review = EditReview(shoot([10, 5, 10, 5, 20], mute: [1, 3]), phrases: rounds, decided: decided([3, 4, 5]), style: .tech)
        review.choose(0, for: review.place[3]!)
        review.choose(0, for: review.place[4]!)
        expect(told(review) == ["clip 1", "1", "clip 3", "2", "5"], "each where its line was: \(told(review))")
        review.set([review.rows.indices.last { review.rows[$0].kind == .mute }!], isOn: false)
        expect(told(review) == ["clip 1", "1+2", "5"], "and in one breath with nothing between: \(told(review))")
        // The same the other way round: the picked take is the first one, and the other was shot later.
        review = EditReview(shoot([10, 5, 20], mute: [1]), phrases: across, decided: decided([1, 3]), style: .tech)
        review.choose(1, for: review.place[1]!)
        expect(told(review) == ["2", "clip 1", "3"], "before the clip without sound: \(told(review))")
    }

    /// Two lines in a row that both have an earlier take, on both sides of another line: they stay in their order.
    static func inARow() {
        let phrases = said(["Here is the lamp I bought today.", "And this is my table.", "It costs forty dollars in the store.", "Here is the lamp I bought today.", "It costs forty dollars in the store."])
        var review = EditReview(shoot([60]), phrases: phrases, decided: decided([2, 4, 5]), style: .tech)
        expect(review.rows.prefix(3).map { $0.line.takes } == [[[2]], [[1], [4]], [[3], [5]]], "rows: \(review.rows.map(\.line.takes))")
        review.choose(0, for: 1)
        review.choose(0, for: 2)
        expect(played(review) == [2, 1, 3], "both from the first round: \(played(review))")
    }

    /// Lines that went though they were said only once are no takes of anything, and one that comes back leaves the rest where it was.
    static func once() {
        let phrases = said(["This is the best lamp I ever had.", "This is the best table I ever had.", "It came from my uncle.", "He got it in a store.", "This is the best chair I ever had."])
        let review = EditReview(shoot([60]), phrases: phrases, decided: decided([1, 5]) { $0.once = [.init(ids: [2, 3, 4], why: "a story")] }, style: .tech)
        expect(review.rows.prefix(3).map(\.line.takes) == [[[1]], [[2, 3, 4]], [[5]]], "a row of its own: \(review.rows.map(\.line.takes))")
        expect(review.places == [.init(kind: .once("a story"), rows: [1])], "one place: \(review.places)")
        var changed = review
        changed.set(phrase: 3, isOn: true)
        expect(played(changed) == [1, 3, 5] && changed.decision.once.isEmpty, "its row is decided: \(played(changed)) \(changed.decision.once)")
        // A long story has a row for each phrase. Those that nobody touched are still gone, with the reason.
        let long = said((1...9).map { "This is part \($0) of a long story." }), story = EditReview(shoot([60]), phrases: long, decided: decided([1]) { $0.once = [.init(ids: Array(2...9), why: "a story")] }, style: .tech)
        expect(story.places.map(\.rows) == [Array(1...8)], "one place with many rows: \(story.places)")
        var told = story
        told.set([3], isOn: true)
        expect(told.decision.once == [.init(ids: [2, 3, 5, 6, 7, 8, 9], why: "a story")], "the others: \(told.decision.once)")
        // Another take of a line that says an address says it too, and nobody has looked at it.
        let home = said(["I live at number ten.", "I live at number ten, everybody.", "Bye."])
        var careful = EditReview(shoot([60]), phrases: home, decided: decided([2, 3]) { $0.careful = [.init(ids: [2], why: "an address")]; $0.unsure = [2, 3] }, style: .tech)
        careful.choose(0, for: 0)
        expect(careful.decision.careful == [.init(ids: [1], why: "an address")] && careful.decision.unsure == [3], "another take: \(careful.decision.careful) \(careful.decision.unsure)")
        careful.set([0], isOn: false)
        expect(careful.decision.careful.isEmpty, "and none")
        // Only the words of it that are in the video.
        var half = EditReview(shoot([60]), phrases: said(["I live at number ten,", "and the key is under the mat.", "I live at number ten, and the key is under the mat."], pause: 0.5), decided: decided([3]) { $0.careful = [.init(ids: [3], why: "an address")] }, style: .tech)
        half.choose(0, for: 0)
        half.set(phrase: 2, isOn: false)
        expect(played(half) == [1] && half.decision.careful == [.init(ids: [1], why: "an address")], "without what was left out of it: \(half.decision.careful)")
        // The rules on this Mac name lines by comparing words, and give no reason. That comparison finds the takes too.
        let tries = said(["This is the best lamp I ever had.", "This is the best lamp that I ever had.", "It came from my uncle."])
        func rows(_ why: String) -> [[[Int]]] { EditReview(shoot([60]), phrases: tries, decided: decided([2, 3]) { $0.once = [.init(ids: [1], why: why)] }, style: .tech).rows.filter { $0.kind == .line }.map(\.line.takes) }
        expect(rows("") == [[[1], [2]], [[3]]] && rows("an opinion") == [[[1]], [[2]], [[3]]], "named without a reason, and with one: \(rows("")) \(rows("an opinion"))")
    }

    /// Sounds that were picked go with the line they are heard with.
    static func sounds() {
        let phrases = said(["This is the lamp.", "", "", "It costs forty dollars.", "", "No idea why.", "This is the lamp, folks."], pause: 0.5)
        var review = EditReview(shoot([60]), phrases: phrases, decided: decided([1, 2, 3, 4, 5]), style: .tech)
        expect(review.rows.prefix(2).map { $0.line.picked.map { $0 } } == [0, 0] && review.rows[0].line.takes[0] == [1, 2, 3] && review.rows[1].line.takes[0] == [4, 5], "each with its line: \(review.rows.map(\.line.takes))")
        review.set([0], isOn: false)
        expect(played(review) == [4, 5], "and they go with it: \(played(review))")
        // One of its own that is taken out by hand is not heard any more, however short the pause around it is.
        for (style, pause) in [(EditStyle.tech, 0.9), (.vlog, 0.6)] {
            let talk = said(["We drove around for hours and hours that day.", "It was a very long way, and it was cold.", "", "Then we came to the sea, and nobody was there.", "And that is all there is to tell about it."], pause: pause)
            for pauses in EditReview.Pauses.allCases {
                var out = EditReview(shoot([60]), phrases: talk, decided: decided([1, 2, 3, 4, 5]), style: style)
                out.pause(pauses)
                guard let row = out.rows.firstIndex(where: { $0.kind == .noise }) else { expect(style == .vlog && out.place[3] != nil, "\(style): it has a row, or one with others: \(out.rows.map(\.line.takes))"); continue }
                let before = out.seconds
                out.set([row], isOn: false)
                let noise = talk[2].stretch, heard = out.pieces().filter { Double($0.first) < noise.end * 30 - 1 && Double($0.end) > noise.start * 30 + 1 }
                expect(out.seconds < before && heard.isEmpty && played(out) == [1, 2, 4, 5], "\(style), \(pauses) pauses: \(before) and \(out.seconds) s, still in \(heard)")
                expect(out.pieces(leaveCuts: true).contains { !$0.isOn && $0.phrases == [3] }, "and it is there switched off")
            }
        }
        // And so is the shortest word.
        var word = said(["We took it to the lake.", "Yeah.", "And it still works."], pause: 2)
        word[1].stretch.end = word[1].stretch.start + 0.15
        var short = EditReview(shoot([30]), phrases: word, decided: decided([1, 2, 3]), style: .tech)
        short.set([short.place[2]!], isOn: false)
        expect(short.pieces(leaveCuts: true).contains { !$0.isOn && $0.phrases == [2] }, "a word: \(short.pieces(leaveCuts: true).map { "\($0.isOn ? "" : "-")\($0.phrases)" })")
        // One that is heard before anything is said belongs to what comes.
        let first = EditReview(shoot([60]), phrases: said(["", "This is the lamp."], pause: 0.5), decided: decided([1, 2]), style: .tech)
        expect(first.rows.map(\.line.takes) == [[[1, 2]], []], "before the first line: \(first.rows.map(\.line.takes))")
    }

    static func shots() {
        let phrases = said(["This is the lamp.", "It costs forty dollars."], pause: 25), shoot = shoot([60, 10, 8], mute: [2])
        var review = EditReview(shoot, phrases: phrases, decided: decided([1, 2]), style: .tech)
        expect(review.rows.map(\.kind) == [.line, .shot, .line, .shot, .shot, .mute], "rows: \(review.rows.map(\.kind))")
        let picked = review.pieces()
        expect(picked.count == 3, "two lines and the clip without sound: \(picked.count)")
        review.set([1], isOn: true)
        let pieces = review.pieces()
        expect(pieces.count == 2 && pieces[0].phrases == [1, 2] && pieces[0].frames > picked[0].frames + picked[1].frames + 200, "the pause between them is in: \(pieces.map(\.frames)) \(picked.map(\.frames))")
        review.set([1, 5], isOn: false)
        expect(review.pieces().map(\.recording) == [0, 0], "without the clip that has no sound: \(review.pieces().map(\.recording))")
        expect(review.pieces(leaveCuts: true).filter { !$0.isOn }.map(\.recording) == [1, 2], "which is left there switched off: \(review.pieces(leaveCuts: true).map { "\($0.recording) \($0.isOn)" })")
        review.set([4], isOn: true)
        expect(review.pieces().last.map { $0.recording == 1 && $0.frames == 300 && $0.phrases.isEmpty } == true, "a whole shot without a word: \(review.pieces().map { "\($0.recording): \($0.first)-\($0.end)" })")
        let run = review.run()
        expect(run.begins.map { $0 != nil } == [true, false, true, false, true, false] && run.order.map(\.row) == [0, 2, 4] && abs(run.seconds - review.seconds) < 0.001, "where they begin: \(run.begins)")
        expect(run.row(at: 0) == 0 && run.row(at: (run.begins[2] ?? 0) + 0.1) == 2 && run.row(at: 1000) == 4, "what is heard, and the breath before the first line belongs to it: \(run.order)")
        var glimpse = review
        glimpse.open(with: [2])
        let begin = glimpse.run().order.first?.begin ?? 0
        expect(begin > 1 && glimpse.run().row(at: 0) == nil && glimpse.run().row(at: begin - 0.01) == nil && glimpse.run().row(at: begin) == 0, "in the teaser it is no line: \(begin)")
        for row in review.rows.indices { glimpse.set([row], isOn: false) }
        expect(glimpse.run().row(at: 0) == nil && glimpse.run().seconds == 0, "nothing at all: \(glimpse.run().order)")
        // One that went, as if it was back. The review stays as it is.
        expect(review.run(with: [5]).begins[5] != nil && !review.isOn(5) && review.run(with: [0]).begins == run.begins, "with one that went")
        expect(review.pieces(of: 1).first.map { $0.frames >= 240 } == true && review.pieces(of: 5).first?.recording == 2 && review.pieces(of: 0).first?.phrases == [1], "each by itself")
        // A clip with nothing in it but a laugh that was picked. Without the laugh all of it is there, switched off.
        var laugh = EditReview(self.shoot([10, 12]), phrases: said(["This is the lamp."]) + said([""], in: 1, from: 2), decided: decided([1, 2]), style: .tech)
        laugh.set([laugh.place[2]!], isOn: false)
        expect(laugh.pieces(leaveCuts: true).filter { $0.recording == 1 } == [EditPiece(recording: 1, first: 0, end: 360, isOn: false, phrases: [])], "a clip without its laugh: \(laugh.pieces(leaveCuts: true))")
        // A clip without sound that is in the timeline in two parts is as long as both, and is over when the second one is.
        var parted = self.shoot([10, 40, 5], mute: [1])
        parted.recordings[1].parts = [EditStretch(start: 5, end: 10), EditStretch(start: 25, end: 35)]
        let two = EditReview(parted, phrases: said(["This is the lamp."]) + said(["It costs forty dollars."], in: 2, from: 2), decided: decided([1, 2]), style: .tech), silent = two.rows.indices.first { two.rows[$0].kind == .mute }!, whole = two.run()
        expect(two.length(of: silent) == 15 && abs((whole.ends[silent] ?? 0) - (whole.begins[silent] ?? 0) - 15) < 0.001 && two.length(of: 0) == two.rows[0].stretch.length, "in two parts: \(two.length(of: silent)) s, \(String(describing: whole.begins[silent])) to \(String(describing: whole.ends[silent]))")
    }

    static func teaser() {
        let phrases = said(["This is the lamp.", "Whoa, it is on fire!", "It costs forty dollars.", "I am never buying this again."])
        var review = EditReview(shoot([60]), phrases: phrases, decided: decided([1, 2, 3]) { $0.opening = [2]; $0.openings = [3] }, style: .tech)
        expect(review.pieces().filter(\.isOpening).flatMap(\.phrases) == [2] && played(review) == [1, 2, 3], "a copy of the line")
        review.open(with: [4])
        expect(review.pieces().filter(\.isOpening).flatMap(\.phrases) == [4] && played(review) == [1, 2, 3, 4], "one that had gone comes back for it: \(played(review))")
        // Without the line there is no teaser of it either: it promises what comes.
        review.set([review.place[4]!], isOn: false)
        expect(!review.pieces().contains(where: \.isOpening) && review.opening.isEmpty, "the line is out")
        review.set([review.place[4]!], isOn: true)
        expect(review.opening == [4], "and the teaser comes back with it")
        review.set([review.place[4]!], isOn: false)
        review.open(with: [])
        expect(!review.pieces().contains(where: \.isOpening) && played(review) == [1, 2, 3], "none")
        expect(review.teasers == [[2], [3], [4]], "what there is to choose from, with the editor's own: \(review.teasers)")
        // Two lines, both said twice, are the teaser. With an earlier take of the second they stay in their order.
        let lines = ["Here is the first thing about this phone.", "The battery lasts for two days."], twice = said(lines + lines + ["Bye everybody, see you next week."], pause: 0.5)
        var both = EditReview(shoot([60]), phrases: twice, decided: decided([3, 4, 5]) { $0.opening = [3, 4] }, style: .tech)
        both.choose(0, for: both.place[4]!)
        expect(both.opening == [3, 2] && both.pieces().filter(\.isOpening).flatMap(\.phrases) == [3, 2] && played(both) == [3, 2, 5], "in the order of the video: \(both.pieces().filter(\.isOpening).flatMap(\.phrases))")
        // A teaser that is a part of a line: with the other take it is that one, and with the first one the same part again.
        let part = said(["We took it to the lake,", "and it still works.", "We took it to the lake, and it still works."], pause: 0.5)
        var half = EditReview(shoot([60]), phrases: part, decided: decided([1, 2]) { $0.opening = [2] }, style: .tech)
        let takes = half.rows[0].line.takes
        expect(takes == [[1, 2], [3]], "one line with two takes: \(takes)")
        half.choose(1, for: 0)
        expect(half.opening == [3], "of the other take all of it: \(half.opening)")
        half.choose(0, for: 0)
        expect(half.opening == [2] && half.changes == 0, "and then as it was: \(half.opening), \(half.changes) changes")
        // Another take that is too long for one: there is none, until the first take is back.
        let long = said(["Whoa, it is on fire again!", "Whoa, it is on fire again! " + (1...50).map { "word\($0)" }.joined(separator: " ")])
        var gone = EditReview(shoot([60]), phrases: long, decided: decided([1]) { $0.opening = [1] }, style: .tech)
        expect(gone.rows[0].line.takes == [[1], [2]], "one line: \(gone.rows.map(\.line.takes))")
        gone.choose(1, for: 0)
        expect(gone.opening.isEmpty && !gone.pieces().contains(where: \.isOpening) && gone.choices.opening == [1], "too long: \(gone.opening)")
        gone.choose(0, for: 0)
        expect(gone.opening == [1] && gone.changes == 0, "and back: \(gone.opening)")
        // A breath that was suggested is no card.
        let breath = EditReview(shoot([60]), phrases: said(["This is the lamp.", ""]), decided: decided([1, 2]) { $0.openings = [2, 1] }, style: .tech)
        expect(breath.teasers == [[1]], "only what is said: \(breath.teasers)")
        // Another take of its line is another teaser too. A teaser is a glimpse, and fifteen seconds are none.
        let again = said(["Whoa, it is on fire!", "Whoa, it is on fire again!", (1...50).map { "word\($0)" }.joined(separator: " ")])
        var other = EditReview(shoot([60]), phrases: again, decided: decided([2, 3]) { $0.opening = [2] }, style: .tech)
        other.choose(0, for: 0)
        expect(other.choices.opening == [1] && other.pieces().first?.phrases == [1], "the teaser follows: \(other.choices.opening)")
        // That is one change, and so is a line that takes the teaser with it. Another one, or none, is a change of its own.
        expect(other.changes == 1 && !other.hasOtherTeaser, "one change: \(other.changes)")
        var out = other
        out.set([0], isOn: false)
        expect(out.opening.isEmpty && out.changes == 1, "with its line: \(out.changes)")
        out = other
        out.open(with: [])
        expect(out.changes == 2 && out.hasOtherTeaser, "none: \(out.changes)")
        out.undo()
        out.undo()
        expect(out.changes == 0 && !out.hasOtherTeaser, "and back: \(out.changes)")
        // More of the same line is another teaser, though the line is as it was picked.
        var more = EditReview(shoot([60]), phrases: said(["Whoa, it is on fire", "because of the lamp."], pause: 0.4), decided: decided([1, 2]) { $0.opening = [2] }, style: .tech)
        expect(more.rows[0].line.takes == [[1, 2]] && more.open(with: [1, 2]) && more.changes == 1 && more.hasOtherTeaser, "all of the line: \(more.changes)")
        // One that was made for a video without one, and gone with its line: the video begins as it was picked.
        more = EditReview(shoot([60]), phrases: phrases, decided: decided([1, 2, 3]), style: .tech)
        more.open(with: [2])
        more.set([more.place[2]!], isOn: false)
        expect(more.changes == 1 && more.opening.isEmpty && !more.hasOtherTeaser, "one that came and went: \(more.changes)")
        expect(!other.open(with: [3]) && other.choices.opening == [1] && other.open(with: []) && other.teasers == [[2], [1]], "too long for one: \(other.choices.opening) \(other.teasers)")
        // One that the editor has made is still among them when another one was tried.
        var own = EditReview(shoot([60]), phrases: phrases, decided: decided([1, 2, 3]) { $0.opening = [2]; $0.openings = [3] }, style: .tech)
        own.open(with: [1])
        own.open(with: [3])
        expect(own.teasers == [[2], [3], [1]] && kept(own).teasers == own.teasers, "with the editor's own: \(own.teasers)")
        let before = own.choices
        own.open(with: [3])
        own.undo()
        expect(before.opening == [3] && own.choices.opening == [1], "the same again is no change: \(own.choices.opening)")
        // One of two lines that nobody asked for is offered as a whole.
        let offered = EditReview(shoot([60]), phrases: phrases, decided: decided([1, 2, 3]) { $0.teaser = [1, 2]; $0.openings = [3] }, style: .tech)
        expect(offered.teasers == [[1, 2], [3]] && offered.opening.isEmpty && offered.changes == 0 && kept(offered).teasers == offered.teasers, "offered, and not in the video: \(offered.teasers)")
    }

    static func goingBack() {
        let phrases = said(["This is the lamp.", "It costs forty dollars.", "This is the lamp, everybody."])
        var review = EditReview(shoot([60]), phrases: phrases, decided: decided([2, 3]) { $0.once = [] }, style: .tech)
        let first = review.choices
        review.set([0], isOn: true)
        review.set([0], isOn: true)
        expect(!review.canUndo, "nothing to take back when nothing changed: it was in already")
        review.set([0, 1], isOn: false)
        review.pause(.short)
        expect(review.changes == 3 && review.decision.keep.isEmpty && review.decision.byHand == [1, 2, 3], "all out: \(review.decision.byHand)")
        review.undo(); review.undo()
        expect(review.choices == first && !review.canUndo && review.canRedo && review.changes == 0, "taken back")
        review.redo()
        expect(review.decision.keep.isEmpty && review.choices.pauses == .usual, "and done again")
        review.startOver()
        expect(review.choices == first && review.canUndo, "from the beginning")
        review.undo()
        expect(review.decision.keep.isEmpty, "which can be taken back too")
        // Long pauses keep what is between two lines, short ones cut it.
        let near = said(["This is the lamp.", "It costs forty dollars.", "I like it."], pause: 0.7)
        var pauses = EditReview(shoot([60]), phrases: near, decided: decided([1, 2, 3]), style: .tech)
        expect(pauses.pieces().count == 1, "as usual")
        pauses.pause(.short)
        expect(pauses.pieces().count == 3, "shorter: \(pauses.pieces().count)")
    }

    /// The way of a cut through its files.
    static func kept(_ review: EditReview) -> EditReview {
        func through<Value: Codable>(_ value: Value) -> Value { try! JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value)) }
        return EditReview(review.shoot, phrases: through(review.phrases), decided: through(review.decided), style: review.style, kept: (through(review.rows), through(review.choices)))
    }

    /// A cut that was put away and is opened again, by this helper or by a later one that makes other rows of the same phrases.
    static func keeping() {
        let phrases = said(["This is the lamp.", "It costs forty dollars.", "This is the lamp, everybody.", "", "I would not buy it again."], pause: 7), shoot = shoot([80, 10], mute: [1])
        var review = EditReview(shoot, phrases: phrases, decided: decided([2, 3, 4]), style: .tech)
        let shot = review.rows.indices.first { review.rows[$0].kind == .shot }!
        review.choose(0, for: review.place[3]!)
        review.set([review.place[5]!, shot], isOn: true)
        review.set([review.rows.count - 1, review.place[4]!], isOn: false)
        review.open(with: [2])
        let again = kept(review)
        expect(again.choices == review.choices && again.decision == review.decision && !again.canUndo && again.changes == 6, "as it was left: \(again.choices) and \(review.choices), \(again.changes) changes")
        expect(again.picks == review.picks && again.places == review.places && again.rows == review.rows, "and what was picked is known")
        // Rows that this version would not make come back as they were. Changes that do not fit them are left out.
        var rows = review.rows
        rows.removeLast()
        let other = EditReview(shoot, phrases: phrases, decided: review.decided, style: .tech, kept: (rows, review.choices))
        expect(other.rows == rows && other.choices == other.picks, "rows of another version: \(other.rows.count)")
        // V and V again: the other take is still the one that is in.
        review.set([review.place[3]!], isOn: false)
        review.set([review.place[3]!], isOn: true)
        expect(review.choices.takes[review.place[3]!] == 0, "it comes back with the take it had")
    }

    // MARK: By chance

    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 | (state << 31) & 0xFFFF_FFFF_0000_0000 }
        mutating func below(_ end: Int) -> Int { Int(next() % UInt64(max(1, end))) }
        mutating func chance(_ share: Double) -> Bool { Double(next() % 10_000) < share * 10_000 }
        mutating func between(_ low: Double, _ high: Double) -> Double { low + (high - low) * Double(next() % 10_000) / 10_000 }
    }

    /// Shoots of all kinds, with changes of all kinds.
    static func byChance() {
        let words = ["phone", "battery", "screen", "camera", "really", "good", "bad", "we", "put", "the", "in", "drawer", "controller", "speaker", "week", "update", "root", "launch", "button", "case"]
        for seed in 0..<400 {
            var dice = Dice(state: UInt64(seed) &* 7919 &+ 17), phrases = [EditPhrase](), lengths = [Double](), mute = Set<Int>(), script = [[String]]()
            for recording in 0..<(1 + dice.below(4)) {
                if dice.chance(0.15) { mute.insert(recording); lengths.append(dice.between(1, 20)); continue }
                var at = dice.between(0, 3)
                var own = [EditPhrase]()
                for _ in 0..<dice.below(25) {
                    // Half of what is said was said before, more or less.
                    var line = !script.isEmpty && dice.chance(0.5) ? script[max(0, script.count - 1 - dice.below(6))] : (0..<(1 + dice.below(9))).map { _ in words[dice.below(words.count)] }
                    if dice.chance(0.3) { line = Array(line.prefix(1 + dice.below(line.count))) }
                    let isNoise = dice.chance(0.15), text = isNoise ? [] : line
                    if !isNoise { script.append(line) }
                    let length = isNoise ? dice.between(0.05, 3) : Double(text.count) * 0.3
                    own.append(EditPhrase(id: phrases.count + own.count + 1, recording: recording, stretch: EditStretch(start: at, end: at + length), words: text.enumerated().map { SpokenWord(text: $1, start: at + Double($0) * 0.3, end: at + Double($0 + 1) * 0.3) }, before: 0, after: 0, level: 0, peak: 0))
                    at += length + (dice.chance(0.1) ? 0 : dice.between(0.05, 6))
                }
                let end = at + dice.between(0, 4)
                for index in own.indices { own[index].before = own[index].stretch.start - (index > 0 ? own[index - 1].stretch.end : 0); own[index].after = (index + 1 < own.count ? own[index + 1].stretch.start : end) - own[index].stretch.end }
                phrases += own
                lengths.append(max(1, (end * 30).rounded(.up) / 30))
            }
            let style: EditStyle = dice.chance(0.5) ? .tech : .vlog, shoot = shoot(lengths, mute: mute)
            let keep = phrases.filter { _ in dice.chance(0.45) }.map(\.id)
            var review = EditReview(shoot, phrases: phrases, decided: decided(keep) { decision in if dice.chance(0.5), let id = keep.first { decision.hold[id] = 1.5 } }, style: style)
            let ids = review.rows.flatMap(\.line.ids)
            expect(Set(ids).count == ids.count && Set(phrases.filter { !$0.isSilent || keep.contains($0.id) }.map(\.id)) == Set(ids), "\(seed): every phrase is in one row")
            for leaves in [false, true] {
                let plain = EditPlanner.pieces(shoot, phrases: phrases, decision: review.decided, rhythm: .of(style), leaveCuts: leaves)
                expect(review.pieces(leaveCuts: leaves) == plain, "\(seed): untouched it is what was decided")
            }
            guard !review.rows.isEmpty else { continue }
            var states = [review.choices]
            for _ in 0..<12 {
                let row = dice.below(review.rows.count), takes = review.rows[row].line.takes.count
                if takes > 1, dice.chance(0.6) { review.choose(dice.below(takes), for: row) }
                else if let id = review.rows[row].line.ids.randomElement(using: &dice), dice.chance(0.3) { review.set(phrase: id, isOn: dice.chance(0.4)) }
                else { review.set([row, dice.below(review.rows.count)], isOn: dice.chance(0.5)) }
                if review.choices != states.last { states.append(review.choices) }
                check(review, seed, leaves: dice.chance(0.5))
            }
            expect(kept(review).pieces() == review.pieces(), "\(seed): kept and opened again")
            for state in states.dropLast().reversed() { review.undo(); expect(review.choices == state, "\(seed): one step back") }
        }
    }

    /// What has to be true of a video, whatever was chosen.
    static func check(_ review: EditReview, _ seed: Int, leaves: Bool) {
        let pieces = review.pieces(leaveCuts: leaves), decision = review.decision, on = pieces.filter(\.isOn)
        // Every line that was chosen is in it once, in the order of the rows.
        let wanted = review.rows.indices.filter { [.line, .noise].contains(review.rows[$0].kind) }.flatMap { row in review.isOn(row) ? review.rows[row].line.takes[review.choices.takes[row]].filter { !review.choices.without.contains($0) } : [] }
        let silent = Set(review.phrases.filter(\.isSilent).map(\.id)), found = on.flatMap(\.phrases)
        expect(found.filter { !silent.contains($0) } == wanted.filter { !silent.contains($0) }, "\(seed): in the video \(found), chosen \(wanted)")
        expect(Set(found) == decision.keep, "\(seed): \(Set(found).symmetricDifference(decision.keep)) is wrong")
        // No frame of the footage is there twice, and none is outside of it. The silence beside a line can be, when another take is in the
        // video: around that one and around its neighbor. But no other words come with it, beyond the few frames that a word without any
        // silence around it takes of what is beside it.
        for recording in review.shoot.recordings.indices {
            let own = pieces.filter { $0.recording == recording }.sorted { $0.first < $1.first }
            for (one, next) in zip(own, own.dropFirst()) where one.stands == nil && next.stands == nil { expect(one.end <= next.first, "\(seed): \(one.first)-\(one.end) \(one.phrases) and \(next.first)-\(next.end) \(next.phrases) of recording \(recording) share frames") }
            expect(own.allSatisfy { $0.frames > 0 && $0.first >= 0 && $0.end <= review.shoot.frames(of: review.shoot.recordings[recording].asset).upperBound }, "\(seed): outside of the file")
            for piece in own { for phrase in review.phrases where phrase.recording == recording && !phrase.isSilent && !piece.phrases.contains(phrase.id) {
                let start = review.shoot.place(of: phrase.stretch.start, in: recording), end = review.shoot.place(of: phrase.stretch.end, in: recording)
                expect(min(end, Double(piece.end)) - max(start, Double(piece.first)) <= 7, "\(seed): \(piece.first)-\(piece.end) \(piece.phrases)\(piece.isOn ? "" : " off")\(piece.stands == nil ? "" : " moved") has \(phrase.id) in it, \(Int(start))-\(Int(end))")
            } }
        }
        // Of what is said each line is there from its beginning to its end.
        for piece in on { for id in piece.phrases {
            let phrase = review.phrases[id - 1], start = review.shoot.place(of: phrase.stretch.start, in: phrase.recording)
            expect(piece.recording == phrase.recording && Double(piece.first) <= start + 1.001, "\(seed): the beginning of \(id) is cut off, \(piece.first) for \(start)")
        } }
        expect(pieces.map(\.spot) == pieces.map(\.spot).sorted(), "\(seed): out of order")
        // Each row that is in begins somewhere, in the order of the rows.
        let run = review.run()
        expect(review.rows.indices.allSatisfy { (run.begins[$0] != nil) == review.isOn($0) }, "\(seed): begins \(review.rows.indices.filter { (run.begins[$0] != nil) != review.isOn($0) }.map { "\(review.rows[$0])" })")
        expect(run.order.map(\.row) == run.order.map(\.row).sorted(), "\(seed): the video goes \(run.order.map(\.row))")
        // A sound that was taken out by hand is not heard any more.
        for (number, row) in review.rows.enumerated() where row.kind == .noise && !review.isOn(number) {
            let low = review.shoot.place(of: row.stretch.start, in: row.recording), high = review.shoot.place(of: row.stretch.end, in: row.recording)
            expect(!on.contains { $0.recording == row.recording && min(high, Double($0.end)) - max(low, Double($0.first)) > 7 }, "\(seed): the sound at \(Int(low))-\(Int(high)) of \(row.recording) was taken out")
        }
        // Every chosen take can be heard by itself.
        for row in review.rows.indices.prefix(6) { expect(!review.pieces(of: row).isEmpty, "\(seed): row \(row) has nothing to play") }
    }
}
