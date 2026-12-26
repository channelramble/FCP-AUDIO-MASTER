import Foundation

/// Checks for the parts of the helper that do not need Final Cut Pro.
/// Run: swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions}.swift tests/{ClipFixture,CaptionTests}.swift -o /tmp/caption-tests && /tmp/caption-tests Helper/Resources/ConnectedTitle.plist
@main struct CaptionTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message)") }
    }

    static func words(_ list: [(Double, Double, String)]) -> [SpokenWord] {
        list.map { SpokenWord(text: $0.2, start: $0.0, end: $0.1) }
    }

    static func main() throws {
        let frame = 1.0 / 60

        // A cut shorter than a second keeps only the words heard inside it and fills the cut.
        let street = words([(19.16, 19.34, "Oh,"), (19.34, 19.52, " excuse"), (19.52, 19.76, " me,"), (19.76, 19.82, " are"), (19.82, 19.94, " you"),
                            (19.94, 20.12, " free?"), (20.48, 20.90, " What's"), (20.90, 20.96, " going"), (20.96, 21.20, " on?"), (21.32, 21.74, " Yeah,")])
        let short = CaptionBuilder.titles(words: street, clipStart: 20.3167, clipFrames: 51, frame: frame)
        expect(short == [CaptionTitle(text: "\"What's going on?\"", startFrame: 0, frames: 51)], "short cut: \(short)")

        // Every caption is quoted once, stays inside the clip and never overlaps the next.
        let long = CaptionBuilder.titles(words: street, clipStart: 19, clipFrames: 180, frame: frame)
        expect(long.map(\.text) == ["\"Oh, excuse me, are you free?\"", "\"What's going on?\"", "\"Yeah,\""], "sentences: \(long.map(\.text))")
        for (index, title) in long.enumerated() {
            expect(title.frames > 0 && title.startFrame >= 0 && title.startFrame + title.frames <= 180, "inside clip: \(title)")
            if index > 0 { expect(long[index - 1].startFrame + long[index - 1].frames <= title.startFrame, "no overlap at \(index)") }
        }

        // A quick reply holds in a real pause. In continuous speech a stretched word used to
        // push the answer completely off the cut.
        let quick = CaptionBuilder.titles(words: words([(1, 1.12, "No!")]), clipStart: 0, clipFrames: 180, frame: frame)
        expect(quick == [CaptionTitle(text: "\"No!\"", startFrame: 60, frames: 54)], "a quick reply in silence: \(quick)")
        let nearCut = CaptionBuilder.titles(words: words([(0, 2, "Where?"), (1.55, 2, "There.")]), clipStart: 0, clipFrames: 120, frame: frame)
        expect(nearCut.map(\.text) == ["\"Where?\"", "\"There.\""] && nearCut[1].frames >= 24 && nearCut[1].startFrame + nearCut[1].frames == 120, "the reply survives: \(nearCut)")
        let oneFrame = CaptionBuilder.titles(words: words([(0, 0.01, "Who?"), (0, 0.01, "You.")]), clipStart: 0, clipFrames: 1, frame: frame)
        expect(oneFrame == [CaptionTitle(text: "\"Who?\" \"You.\"", startFrame: 0, frames: 1)], "a one-frame cut loses no words: \(oneFrame)")

        // Tight exchanges, overlapping recognizer times and tails at the cut. A hard minimum
        // would leave the last few titles seconds behind in a fast conversation.
        for fps in [23.976, 25, 29.97, 50, 59.94, 60] {
            for step in [0.15, 0.26, 0.5, 1.0] {
                var talk = [SpokenWord]()
                for i in 0..<20 {
                    let time = Double(i) * step
                    talk.append(SpokenWord(text: "Line\(i).", start: time, end: min(20 * step, time + 0.45)))
                }
                let frames = Int((20 * step * fps).rounded())
                let titles = CaptionBuilder.titles(words: talk, clipStart: 0, clipFrames: frames, frame: 1/fps)
                expect(titles.map(\.text) == talk.map { "\"\($0.text)\"" }, "all the answers at \(fps) and \(step)")
                var free = 0
                for (title, word) in zip(titles, talk) {
                    expect(abs(Double(title.startFrame) / fps - word.start) <= 0.20, "a reply moved away from the words: \(title)")
                    expect(title.startFrame >= free && title.frames > 0 && title.startFrame + title.frames <= frames, "inside cut and separate: \(title)")
                    free = title.startFrame + title.frames
                }
            }
        }

        // A long sentence is split near its middle, and silence starts a new caption.
        let sentence = words([(0.0, 0.2, "yeah,"), (0.2, 0.4, "hi,"), (0.4, 0.5, "I"), (0.5, 0.7, "just"), (0.7, 0.9, "want"), (0.9, 1.0, "to"),
                              (1.0, 1.2, "ring"), (1.2, 1.4, "this"), (1.4, 1.6, "up,"), (1.6, 2.0, "please."), (4.0, 4.3, "okay")])
        let split = CaptionBuilder.titles(words: sentence, clipStart: 0, clipFrames: 300, frame: frame)
        expect(split.count == 3 && split.allSatisfy { $0.text.count <= CaptionBuilder.maxCharacters + 2 }, "split: \(split.map(\.text))")
        expect(split.first?.text.hasPrefix("\"Yeah,") == true, "first caption is capitalized: \(split.first?.text ?? "")")
        expect(split.last?.text == "\"okay\"", "pause starts a caption: \(split.last?.text ?? "")")

        // The first caption begins with a capital, but a name that is written with a small letter keeps it. An "&" that arrives by
        // itself is a word, and punctuation belongs to the word before it. Until 3.4.2 these were "IPhone" and "salt& pepper".
        func said(_ list: [String]) -> [String] {
            CaptionBuilder.titles(words: list.enumerated().map { SpokenWord(text: $0.element, start: Double($0.offset) * 0.3, end: Double($0.offset) * 0.3 + 0.3) }, clipStart: 0, clipFrames: list.count * 18, frame: frame).map(\.text)
        }
        for (heard, caption) in [
            (["iPhone", "cases", "are", "slippery."], "\"iPhone cases are slippery.\""), (["eSIM", "only."], "\"eSIM only.\""), (["it", "is", "an", "iPhone."], "\"It is an iPhone.\""),
            (["ähm,", "nein."], "\"Ähm, nein.\""), (["salt", "&", "pepper", "."], "\"Salt & pepper.\""), (["AT&T", "store"], "\"AT&T store\""), (["wait", ",", "what", "?"], "\"Wait, what?\""),
        ] { expect(said(heard) == [caption], "\(heard): \(said(heard)), not \(caption)") }

        // A word cut by the edit counts only when at least half of it is heard.
        let edge = words([(0.0, 0.4, "Hello"), (0.9, 1.3, "there")])
        expect(CaptionBuilder.words(edge, from: 0.3, to: 1.2).map(\.text) == ["there"], "half-heard words")
        expect(CaptionBuilder.titles(words: [], clipStart: 0, clipFrames: 60, frame: frame).isEmpty, "silence makes no captions")

        // A faint word just before the cut joins its sentence. A clearly heard one stays out.
        var faint = words([(28.56, 28.98, "me."), (28.98, 29.10, "Is"), (29.10, 29.58, "that"), (29.58, 30.30, "a"), (30.30, 30.84, "monster?"), (31.08, 31.50, "Yes,")])
        faint[1].confidence = 0.09
        faint[2].confidence = 0.01
        expect(CaptionBuilder.text(CaptionBuilder.words(faint, from: 29.30, to: 30.87)) == "Is that a monster?", "faint edge word joins: \(CaptionBuilder.text(CaptionBuilder.words(faint, from: 29.30, to: 30.87)))")
        let clear = words([(0.6, 0.9, "to"), (0.9, 1.2, "ring"), (1.2, 1.5, "this"), (1.5, 1.8, "up.")])
        expect(CaptionBuilder.text(CaptionBuilder.words(clear, from: 0.9, to: 1.8)) == "ring this up.", "clear edge word stays out")
        expect(CaptionBuilder.quoted("“Already quoted”") == "\"Already quoted\"", "one pair of quotes")

        // Someone quoting someone else. Until 3.4.2 every mark came off both ends of the text, whether they belonged together or
        // not, and one of a pair was lost. Now the caption's own marks are double, and a pair inside them single.
        for (heard, caption) in [
            ("He was like, \"What?\"", "\"He was like, 'What?'\""), ("\"Stop!\" he said.", "\"'Stop!' he said.\""), ("“Hi” and “bye”", "\"'Hi' and 'bye'\""),
            ("\"Hi\" and \"bye\"", "\"'Hi' and 'bye'\""), ("She said “no,” twice.", "\"She said 'no,' twice.\""), ("“He said “hi” to me.”", "\"He said 'hi' to me.\""),
            ("\"\"Twice wrapped\"\"", "\"Twice wrapped\""), ("“ Room inside ”", "\"Room inside\""), ("Er sagte: „Was?“", "\"Er sagte: 'Was?'\""), ("(\"Really?\")", "\"('Really?')\""),
            // Half of a quotation that was divided over two captions has nothing to pair with.
            ("And he was like, \"I don't know.", "\"And he was like, I don't know.\""), ("Maybe tomorrow.\"", "\"Maybe tomorrow.\""), ("“Well", "\"Well\""),
            // Inches are no quotation. A mark after a number still closes one that nothing else closes.
            ("a 4\" by 6\" card", "\"a 4\" by 6\" card\""), ("He's 6'2\" tall and heavy.", "\"He's 6'2\" tall and heavy.\""), ("He said \"I'm 6'2\" tall\" and left.", "\"He said 'I'm 6'2\" tall' and left.\""),
            ("It's 27\"", "\"It's 27\"\""), ("She said \"route 66\" twice.", "\"She said 'route 66' twice.\""), ("“Chapter 4” and “Chapter 5”", "\"'Chapter 4' and 'Chapter 5'\""),
            ("\"Get the 27\" one from 2019\" he said.", "\"'Get the 27\" one from 2019' he said.\""), ("The \"iPhone 15\" has a 6.1\" display.", "\"The 'iPhone 15' has a 6.1\" display.\""),
            // Nothing to change.
            ("It's what you're after, isn't it?", "\"It's what you're after, isn't it?\""), ("  spaces around ", "\"spaces around\""), ("", "\"\""), ("\"", "\"\""),
        ] {
            expect(CaptionBuilder.quoted(heard) == caption, "quoted: \(heard) gives \(CaptionBuilder.quoted(heard)), not \(caption)")
        }
        let reported = CaptionBuilder.titles(words: words([(0, 0.3, "And"), (0.3, 0.5, "he"), (0.5, 0.7, "was"), (0.7, 0.9, "like,"), (0.9, 1.1, "\"I"), (1.1, 1.3, "don't"), (1.3, 1.6, "know."), (1.6, 1.9, "Maybe"), (1.9, 2.4, "tomorrow.\"")]), clipStart: 0, clipFrames: 180, frame: frame)
        expect(reported.map(\.text) == ["\"And he was like, I don't know.\"", "\"Maybe tomorrow.\""], "a quotation over two captions leaves no stray mark: \(reported.map(\.text))")

        // A quotation from the caption before can end in a number. Its closing mark is not an inch mark, and an inch mark in a
        // later caption is not a closing one.
        func divided(_ said: String) -> [String] {
            let list = said.split(separator: " ").enumerated().map { SpokenWord(text: String($0.element), start: Double($0.offset) * 0.3, end: Double($0.offset) * 0.3 + 0.3) }
            return CaptionBuilder.titles(words: list, clipStart: 0, clipFrames: Int(Double(list.count) * 0.3 / frame) + 1, frame: frame).map(\.text)
        }
        for (said, wanted) in [
            ("He told me \"nobody was filming like this back when we started out in 2005\" and I believed him.", ["\"He told me nobody was filming like\"", "\"this back when we started out in 2005\"", "\"and I believed him.\""]),
            ("I asked her \"are you really going to wait for the iPhone 18\" and she just laughed at me.", ["\"I asked her are you really\"", "\"going to wait for the iPhone 18\"", "\"and she just laughed at me.\""]),
            ("He said \"hi\" and then he told everybody in the room that he had bought a new 27\" monitor.", ["\"He said 'hi' and then he\"", "\"told everybody in the room\"", "\"that he had bought a new 27\" monitor.\""]),
            ("The first one is 6\" wide. The second one is 8\".", ["\"The first one is 6\" wide.\"", "\"The second one is 8\".\""]),
            // A quotation that ends in a number, and inches later on. Which mark closes it is told by what can be a size.
            ("She wore the number \"12\" on her jersey. The TV was 50\" wide and we could still barely see her.", ["\"She wore the number '12' on her jersey.\"", "\"The TV was 50\" wide and we\"", "\"could still barely see her.\""]),
            ("They played \"Blink 182\" the whole ride home. Then we set up the 65\" TV.", ["\"They played 'Blink 182' the whole ride home.\"", "\"Then we set up the 65\" TV.\""]),
            ("The \"iPhone 15\" has a 6.1\" display.", ["\"The 'iPhone 15' has a 6.1\" display.\""]),
            ("He said \"get the 27\" one from 2019\" and left.", ["\"He said get the 27\" one\"", "\"from 2019 and left.\""]),
            ("They said \"the 65\" OLED costs 3,000\" and I said no.", ["\"They said the 65\" OLED\"", "\"costs 3,000 and I said no.\""]),
            // The end of a quotation that began in another clip.
            ("That was back in 2005\" and we laughed.", ["\"That was back in 2005 and we laughed.\""]),
        ] {
            let captions = divided(said), marks = captions.joined().filter { $0 == "\"" }.count, expected = wanted.joined().filter { $0 == "\"" }.count
            expect(captions.map { $0.dropFirst().dropLast() }.joined(separator: " ") == wanted.map { $0.dropFirst().dropLast() }.joined(separator: " ") && marks - 2 * captions.count == expected - 2 * wanted.count,
                   "marks of a divided clip: \(captions), not \(wanted)")
        }

        // Japanese and Chinese are written without spaces, and end a sentence with a full stop of their own. Until 3.4.2 there
        // was a space between every two words, and the sentences ran together. Korean has spaces.
        func spaced(_ list: [String]) -> [String] { CaptionBuilder.titles(words: list.enumerated().map { SpokenWord(text: $0.element, start: Double($0.offset) * 0.4, end: Double($0.offset) * 0.4 + 0.4) }, clipStart: 0, clipFrames: list.count * 12, frame: 1.0 / 30).map(\.text) }
        let japanese = spaced(["今日", "は", "天気", "が", "いい", "です", "ね", "。", "散歩", "に", "行き", "ましょう", "。"])
        expect(japanese == ["\"今日は天気がいいですね。\"", "\"散歩に行きましょう。\""], "Japanese: \(japanese)")
        let chinese = spaced(["你", "好", "吗", "？", "我", "很", "好", "！", "谢谢"])
        expect(chinese == ["\"你好吗？\"", "\"我很好！\"", "\"谢谢\""], "Chinese: \(chinese)")
        let mixed = spaced(["この", "カメラ", "は", "USB", "port", "が", "あります", "。"])
        expect(mixed == ["\"このカメラは USB port があります。\""], "other letters keep their spaces: \(mixed)")
        let korean = spaced(["오늘", "날씨가", "좋네요."])
        expect(korean == ["\"오늘 날씨가 좋네요.\""], "Korean: \(korean)")
        let run = spaced(Array(repeating: "今日", count: 24))
        expect(run.count == 2 && run[0].count == run[1].count, "a long sentence is divided in its middle: \(run)")

        // The property-list writer round-trips keyed-archive references.
        let sample = Plist.dict(["a": .array([.uid(3), .int(-1), .int(70000), .real(2160), .bool(true), .string("né"), .data(Data([1, 2, 3]))]), "s": .set([.string("x")])])
        let reread = try BinaryPlist.read(BinaryPlist.write(sample))
        expect(reread == sample, "property-list round trip")

        // The title template turns into clipboard data Final Cut's own layout matches.
        let template = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let format = TimelineFormat(frameDuration: RationalTime(1001, 30000), frameBounds: "{{0, 0}, {1920, 1080}}", colorSpace: 65793, roleSet: Data([9]), titleRole: "role-1")
        let titles = [CaptionTitle(text: "\"Tom & <Jerry>\"", startFrame: 0, frames: 30), CaptionTitle(text: "\"Second\"", startFrame: 45, frames: 15)]
        let data = try TitleArchive.clipboard(template: template, titles: titles, clipFrames: 90, format: format, templateFile: URL(fileURLWithPath: "/tmp/SF Outline.moti"))
        let outer = try BinaryPlist.read(data).dict ?? [:]
        let archive = try KeyedArchive(data: outer["ffpasteboardobject"]?.data ?? Data())
        let root = archive.top["root"]?.uid ?? 0
        let container = archive.members(archive.entries(root)["objects"]).first ?? 0
        let gap = archive.members(archive.reference(container, "containedItems")).first ?? 0
        let pasted = archive.members(archive.reference(gap, "anchoredItems"))
        expect(pasted.count == 2, "two titles on the gap")
        expect(archive.string(container, "clippedRange") == "{(0/1),(90090/30000)}", "container range: \(archive.string(container, "clippedRange") ?? "")")
        expect(archive.string(gap, "clippedRange") == "{(108000000/30000),(90090/30000)}", "gap range")
        if pasted.count == 2 {
            expect(archive.string(pasted[1], "anchorPair") == "{(3600/1),(108045045/30000)}", "anchor: \(archive.string(pasted[1], "anchorPair") ?? "")")
            expect(archive.string(pasted[1], "clippedRange") == "{(108000000/30000),(15015/30000)}", "title range")
            expect(archive.string(pasted[0], "roleUID") == "role-1", "role")
            expect(archive.string(pasted[0], "persistentID") != archive.string(pasted[1], "persistentID"), "fresh identifiers")
            let effect = archive.reference(archive.reference(pasted[0], "effectStack") ?? 0, "customEffect") ?? 0
            let value = archive.members(archive.reference(effect, "effectValues")).first ?? 0
            let scene = String(data: archive.field(value, "data")?.data ?? Data(), encoding: .utf8) ?? ""
            expect(scene.contains("<text>&quot;Tom &amp; &lt;Jerry&gt;&quot;</text>"), "escaped words in the Motion scene")
            expect(scene.contains("offset=\"0\" length=\"15\"/>"), "style run covers the words")
            expect(!scene.contains("@@"), "no template tokens left")
            expect(archive.fields(effect)["cachedVideoWidth"]?.number == 1920, "frame size")
        }
        expect(archive.top["sourceRoleSetData"]?.uid.flatMap { archive.fields($0)["NS.data"]?.data } == Data([9]), "role set passes through")

        // The font and size chosen with Customize Captions go into every caption, the way Final Cut writes a font or a
        // size changed in its inspector: the caption's own value changes, the template's default stays.
        func scene(of data: Data) -> [String] {
            guard let outer = try? BinaryPlist.read(data).dict, let archive = try? KeyedArchive(data: outer["ffpasteboardobject"]?.data ?? Data()) else { return [] }
            let root = archive.top["root"]?.uid ?? 0
            let container = archive.members(archive.entries(root)["objects"]).first ?? 0
            let gap = archive.members(archive.reference(container, "containedItems")).first ?? 0
            return archive.members(archive.reference(gap, "anchoredItems")).map { title in
                let effect = archive.reference(archive.reference(title, "effectStack") ?? 0, "customEffect") ?? 0
                let value = archive.members(archive.reference(effect, "effectValues")).first ?? 0
                return String(data: archive.field(value, "data")?.data ?? Data(), encoding: .utf8) ?? ""
            }
        }
        func attribute(_ xml: String, _ tag: String, _ name: String, after anchor: String? = nil) -> String? {
            guard let from = anchor.map({ xml.range(of: $0)?.upperBound ?? xml.endIndex }) ?? Optional(xml.startIndex),
                  let open = xml.range(of: tag, range: from..<xml.endIndex), let end = xml.range(of: ">", range: open.upperBound..<xml.endIndex),
                  let key = xml.range(of: " \(name)=\"", range: open.upperBound..<end.lowerBound),
                  let close = xml.range(of: "\"", range: key.upperBound..<end.lowerBound) else { return nil }
            return String(xml[key.upperBound..<close.lowerBound])
        }
        // The chosen font, size and frame shape decide whether a line needs breaking. Only the
        // text in the scene wraps. Final Cut uses the single-line display name to verify a paste.
        let wide = "\"One more window, one more window.\""
        let face = "Menlo-Bold"
        let wrapped = CaptionLayout(font: face, size: 115, share: 1).wrapped(wide)
        expect(wrapped == "\"One more window,\none more window.\"", "split at the clause: \(wrapped)")
        expect(CaptionLayout(font: face, size: 60, share: 1).wrapped(wide) == wide, "a line that already fits")
        let portrait = CaptionStyle.share(width: 1080, height: 1920)
        expect(CaptionLayout(font: face, size: 60, share: portrait).wrapped(wide) == wrapped, "a narrower frame")
        let branding = String(repeating: "W", count: 45)
        expect(CaptionLayout(font: face, size: 100, share: 1).wrapped(branding) == branding, "no break inside a name")
        let styledTitle = CaptionTitle(text: wide, startFrame: 5, frames: 65)
        let balanced = try TitleArchive.clipboard(template: template, titles: [styledTitle], clipFrames: 90, format: format, templateFile: URL(fileURLWithPath: "/tmp/SF Outline.moti"), style: CaptionStyle(font: face, size: 115))
        let rendered = scene(of: balanced).first ?? ""
        expect(rendered.contains("<text>\(TitleArchive.xmlEscaped(wrapped))</text>"), "the scene contains a line break")
        expect(rendered.contains("<scenenode name=\"\(TitleArchive.xmlEscaped(wide))\""), "the scene name has no break")
        expect(rendered.contains("offset=\"0\" length=\"\(wrapped.utf16.count)\"/>"), "style covers both lines")
        expect(rendered.components(separatedBy: "name=\"Line Spacing\" id=\"404\"").dropFirst().filter { $0.prefix(90).contains("value=\"6\"") }.count == 2, "both spacing values")
        let parent = try BinaryPlist.read(balanced).dict ?? [:]
        let placed = try KeyedArchive(data: parent["ffpasteboardobject"]?.data ?? Data())
        expect(placed.objects.indices.contains { placed.string($0, "displayName") == wide + " - SF Outline" }, "the paste keeps its single-line title name")

        // A variation selector is part of the preceding Character. XML still sees a bare ampersand or quote.
        let decorated = "AT&\u{FE0F}T <\u{FE0F}3 >\u{FE0F} \"\u{FE0F}."
        let escaped = TitleArchive.xmlEscaped(decorated)
        let parsed = try? XMLDocument(xmlString: "<a name=\"\(escaped)\">\(escaped)</a>")
        expect(parsed?.rootElement()?.attribute(forName: "name")?.stringValue == decorated && parsed?.rootElement()?.stringValue == decorated, "a decorated punctuation mark stays literal in both the scene name and the words")
        expect(TitleArchive.xmlEscaped("a\u{0}\n\u{FFFF}") == "a\u{FFFD}\n\u{FFFD}", "invalid XML scalars keep their place in the style range")

        let standard = scene(of: data)
        let plain = standard.first ?? ""
        expect(plain.contains("<font>SFProDisplay-Bold</font>") && plain.contains("<defaultFont>SFProDisplay-Bold</defaultFont>"), "with nothing chosen the caption keeps the title's font")
        expect(TitleArchive.styled(plain, CaptionStyle()) == plain && TitleArchive.styled(plain, CaptionStyle(font: CaptionStyle.titleFont, size: 100)) == plain, "and the standard style changes nothing at all")
        let styledData = try TitleArchive.clipboard(template: template, titles: titles, clipFrames: 90, format: format, templateFile: URL(fileURLWithPath: "/tmp/SF Outline.moti"), style: CaptionStyle(font: "AvenirNext-Heavy", size: 125))
        let styled = scene(of: styledData)
        expect(styled.count == 2 && styled.allSatisfy { $0.contains("<font>AvenirNext-Heavy</font>") && $0.contains("<defaultFont>SFProDisplay-Bold</defaultFont>") }, "every caption gets the chosen font, and keeps the template's as its default")
        if let first = styled.first {
            expect(first.components(separatedBy: "<font>").count == 2, "one font in the caption, as before")
            expect(attribute(first, "<parameter name=\"Font Size\" ", "value") == "192.7084" && attribute(first, "<parameter name=\"Font Size\" ", "default") == "154.16669999999999", "the size is a quarter larger, the default stays: \(attribute(first, "<parameter name=\"Font Size\" ", "value") ?? "?")")
            expect(attribute(first, "<parameter name=\"Width\" ", "value", after: "<parameter name=\"Outline\" id=\"30\"") == "22.9166", "the outline grows with it: \(attribute(first, "<parameter name=\"Width\" ", "value", after: "<parameter name=\"Outline\" id=\"30\"") ?? "?")")
            expect(first.contains("<text>&quot;Tom &amp; &lt;Jerry&gt;&quot;</text>") && !first.contains("@@"), "the words are as before")
            // Everything else in the scene is as it was.
            let others = zip(plain.components(separatedBy: "\n"), first.components(separatedBy: "\n")).filter { $0 != $1 }
            expect(others.count == 3, "three lines differ, font, size and outline: \(others.count)")
        }
        // The title is made for 16:9 and as high as any frame. In an upright one its margins lay far outside, and so did the words.
        func inside(_ width: Int, _ height: Int, _ style: CaptionStyle = CaptionStyle()) throws -> String {
            let frame = TimelineFormat(frameDuration: RationalTime(1001, 30000), frameBounds: "{{0, 0}, {\(width), \(height)}}", colorSpace: 65793, roleSet: Data([9]), titleRole: "role")
            return scene(of: try TitleArchive.clipboard(template: template, titles: titles, clipFrames: 90, format: frame, templateFile: URL(fileURLWithPath: "/tmp/SF Outline.moti"), style: style)).first ?? ""
        }
        let upright = try inside(1080, 1920), square = try inside(1080, 1080, CaptionStyle(size: 200))
        let numbers = [upright, square].map { scene in
            ["Left Margin\" id=\"323", "Right Margin\" id=\"324", "Font Size", "Top Margin\" id=\"325", "Bottom Margin\" id=\"326"].map { attribute(scene, "<parameter name=\"\($0)\"", "value") ?? "?" }
                + [attribute(scene, "<parameter name=\"Width\" ", "value", after: "<parameter name=\"Outline\" id=\"30\"") ?? "?"]
        }
        expect(numbers == [["-544.2188", "544.2188", "86.7188", "840", "-992", "10.3125"], ["-967.5000", "967.5000", "231.2500", "840", "-992", "27.5000"]], "in an upright and in a square frame: \(numbers)")
        expect(zip(plain.components(separatedBy: "\n"), upright.components(separatedBy: "\n")).filter { $0 != $1 }.count == 4, "two margins, size and outline, and nothing else")
        for (width, height) in [(1920, 1080), (3840, 2160), (1280, 720), (4096, 2160), (3840, 1600)] {
            let same = try inside(width, height) == plain && inside(width, height, CaptionStyle(size: 125)) == TitleArchive.styled(plain, CaptionStyle(size: 125))
            expect(same, "\(width) x \(height): as it always was")
        }

        let odd = TitleArchive.styled(plain, CaptionStyle(font: "Odd&<Font>", size: 100))
        expect(odd.contains("<font>Odd&amp;&lt;Font&gt;</font>"), "a font name is written safely")
        expect(TitleArchive.styled(plain, CaptionStyle(font: nil, size: 50)).contains("value=\"77.0833\""), "a smaller size")

        // The words at a clip's cuts are checked against what the clip says when heard alone.
        func word(_ text: String, _ start: Double, _ end: Double, _ confidence: Double = 0.9) -> SpokenWord { SpokenWord(text: text, start: start, end: end, confidence: confidence) }
        let heard = [word("Right.", -0.92, -0.56), word("Tuesday", -0.56, 0.22), word("will", 0.22, 0.64), word("be", 0.64, 0.76), word("the", 0.76, 0.88), word("day.", 0.88, 1.24), word("Right,", 1.30, 1.66)]
        let byTiming = CaptionBuilder.words(heard, from: 0, to: 1.37).map(\.text)
        expect(byTiming.first == "will", "by its timing alone the first word of the clip is left out")
        let settled = CaptionBuilder.settle(heard, alone: [word("Tuesday", 0, 0.3), word("will", 0.3, 0.5), word("be", 0.5, 0.6), word("the", 0.6, 0.7), word("day", 0.7, 1.2)], from: 0, to: 1.37)
        expect(settled.map(\.text) == ["Tuesday", "will", "be", "the", "day."], "heard alone the clip starts with it, so it is taken in")
        expect(settled.allSatisfy { $0.start >= 0 && $0.end <= 1.37 && $0.end >= $0.start }, "and its time is brought inside the clip")
        let stray = [word("Okay,", -0.1, 0.3), word("go", 0.3, 0.6), word("now.", 0.6, 0.9), word("Then", 1.0, 1.3)]
        expect(CaptionBuilder.settle(stray, alone: [word("go", 0, 0.3), word("now", 0.3, 0.6)], from: 0, to: 0.95).map(\.text) == ["go", "now."], "a word from before the cut that the clip alone does not start with is left out")
        expect(CaptionBuilder.settle(stray, alone: [], from: 0, to: 0.95).map(\.text) == ["Okay,", "go", "now."], "with nothing heard alone the timing decides")
        expect(CaptionBuilder.settle([], alone: [word("Yes.", 0, 0.4)], from: 0, to: 0.5).map(\.text) == ["Yes."], "with nothing heard in the sentence, what the clip alone says stands")
        // How words are written: ordinals in letters, and the editor's own spellings.
        CaptionBuilder.spellings = ["dog": "dawg", "little": "lil'"]
        expect(CaptionBuilder.written("1st") == "first" && CaptionBuilder.written("3rd,") == "third," && CaptionBuilder.written("52") == "52", "ordinals are written out, other numbers stay")
        expect(CaptionBuilder.written("dog?") == "dawg?" && CaptionBuilder.written("Dog") == "Dawg" && CaptionBuilder.written("little") == "lil'" && CaptionBuilder.written("dogs") == "dogs", "the editor's spellings are used, whole words only")
        expect(CaptionBuilder.text([word("That's", 0, 1), word("the", 1, 2), word("1st", 2, 3), word("thing,", 3, 4), word("dog.", 4, 5)]) == "That's the first thing, dawg.", "a caption is written with them")
        CaptionBuilder.spellings = ["appl": "Apple", "eyephone": "iPhone", "couldn't": "could not", "X-RAY": "X-ray", "5th": "5th", "f": "name"]
        expect(CaptionBuilder.written("Eyephone?") == "iPhone?" && CaptionBuilder.written("“Eyephone,”") == "“iPhone,”", "mixed case brands keep their casing and punctuation")
        expect(CaptionBuilder.written("APPL!") == "Apple!" && CaptionBuilder.written("Couldn’t") == "Could not" && CaptionBuilder.written("x-ray") == "X-ray", "case and keyboard apostrophes do not change the key")
        expect(CaptionBuilder.written("5th.") == "5th." && CaptionBuilder.written("1st") == "first", "a custom spelling can override one ordinal")
        expect(CaptionBuilder.written("f***") == "f***", "a spelling cannot change a masked word")
        CaptionBuilder.spellings = ["pro": "Pro Max", "max": "Maxwell", "eyephone": "iPhone"]
        let spokenLine = CaptionBuilder.text([word("My", 0, 1), word("pro", 1, 2), word("is", 2, 3), word("rode.", 3, 4)])
        let original = CaptionTitle(text: CaptionBuilder.quoted(spokenLine), startFrame: 0, frames: 120)
        let corrected = CaptionReviewer.applying([0: "My Pro Max, is red."], to: [original])
        expect(corrected[0].text == "\"My Pro Max, is red.\"", "a fix does not expand an earlier spelling again: \(corrected)")
        let added = CaptionReviewer.applying([0: "My Pro Max or Eyephone?"], to: [original])
        expect(added[0].text == "\"My Pro Max or iPhone?\"", "a genuinely new word still gets its spelling: \(added)")
        CaptionBuilder.spellings = ["iphone": "iPhone", "pro": "Pro Max"]
        expect(CaptionBuilder.reviewed(["An", "iphone", "Pro", "Max,", "Pro?"], replacing: "An iPhone Pro Max.") == "An iPhone Pro Max, Pro Max?", "case-only preferences and an added occurrence after a phrase")
        CaptionBuilder.spellings = ["THERE": "legacy", "there": "preferred", "other": "   "]
        expect(CaptionBuilder.written("there") == "preferred" && CaptionBuilder.written("other") == "other", "a lowercase Terminal key takes priority and a blank cannot erase a word")
        CaptionBuilder.spellings = [:]

        // What Final Cut copies for a selected clip, read back: which file, where in it, how long.
        func read(_ copy: Data) -> String {
            do { let clip = try SourceClip(clipboard: copy); return String(format: "%@ %@ %.2f %d", clip.name, clip.relativePath ?? "-", clip.mediaStart, clip.frames) } catch { return error.localizedDescription }
        }
        var ordinary = ClipFixture()
        let movie = ordinary.media("Original Media/talk.mov", origin: 100)
        let talk = ordinary.clip("Talk", media: movie, from: 12, seconds: 4, origin: 100)
        let ordinaryCopy = ordinary.timeline([talk], seconds: 4)
        expect(read(ordinaryCopy) == "Talk Original Media/talk.mov 12.00 100", "an ordinary clip: \(read(ordinaryCopy))")
        // A recorded voice-over, or sound detached from its video, holds a gap with the sound hung on it. Until 3.4.2 every
        // such clip was refused: "has no media file to transcribe".
        var spoken = ClipFixture()
        let recording = spoken.media("Original Media/vo.caf")
        let vo = spoken.voiceOver("vo1", media: recording, from: 6, seconds: 3)
        let voCopy = spoken.bare(vo)
        expect(read(voCopy) == "vo1 Original Media/vo.caf 6.00 75", "a voice-over is read as the clip it is: \(read(voCopy))")
        // Spoken in several takes it is an audition. Until 3.4.2: Select one clip in the timeline.
        var retold = ClipFixture()
        let first = retold.media("Original Media/vo.caf"), again = retold.media("Original Media/vo 2.caf")
        let tries = [retold.voiceOver("vo1", media: first, from: 6, seconds: 3), retold.voiceOver("vo2", media: again, from: 0, seconds: 3)]
        let chosen = retold.audition(tries)
        let triesCopy = retold.bare(chosen)
        expect(read(triesCopy) == "vo1 Original Media/vo.caf 6.00 75", "a voice-over in two takes: \(read(triesCopy))")
        // Such a copy says nothing of its timeline, and what it says of frames is meant for its own film. That of any other clip tells.
        // The second is a real clip: 8.008 s of a film at 25 frames, detached from it in a project at 23.98.
        expect(SourceClip.timeline(of: voCopy) == nil && SourceClip.timeline(of: triesCopy) == nil && SourceClip.timeline(of: ordinaryCopy)?.frameDuration == RationalTime(1, 25), "only a copy that has the timeline speaks of it")
        for (rate, seconds, frames) in [(RationalTime(1001, 30000), 3.0, 89), (RationalTime(1001, 24000), 8.008, 192), (RationalTime(1, 60), 3.0, 180), (RationalTime(1, 30), 3.016, 90)] {
            var own = ClipFixture(), other = ClipFixture(frame: rate)
            let sound = own.media("Original Media/vo.caf"), film = other.media("Original Media/talk.mov")
            let hung = own.voiceOver("vo1", media: sound, from: 6, seconds: seconds)
            let beside = other.clip("Talk", media: film, from: 12, seconds: 4)
            guard var clip = try? SourceClip(clipboard: own.bare(hung)), let timeline = SourceClip.timeline(of: other.timeline([beside], seconds: 4)) else { expect(false, "neither can be read"); continue }
            clip.play(in: timeline)
            expect(clip.frames == frames && clip.format.frameDuration == rate && clip.duration <= seconds + 0.001 && clip.mediaStart == 6, "\(seconds) s in frames of \(rate): \(clip.frames)")
        }
        if var ordinaryClip = try? SourceClip(clipboard: ordinaryCopy), let before = SourceClip.timeline(of: ordinaryCopy) {
            var other = before
            other.frameDuration = RationalTime(1, 60)
            ordinaryClip.play(in: other)
            expect(ordinaryClip.frames == 100 && ordinaryClip.format == before, "a clip that came with its timeline stays as it is")
        } else { expect(false, "the ordinary clip can be read") }
        var silent = ClipFixture()
        let mute = silent.media("Original Media/mute.mov", hasAudio: false)
        let still = silent.clip("Mute", media: mute, from: 0, seconds: 2)
        let silentCopy = silent.timeline([still], seconds: 2)
        expect(read(silentCopy) == "“Mute” has no audio to transcribe.", "a clip without sound says so: \(read(silentCopy))")
        // Clips that hold other clips, in the main storyline and connected to a clip. Until 3.4.2 a synchronized one was said to have
        // "no media file to transcribe".
        for kind in ClipFixture.Holding.allCases {
            var group = ClipFixture()
            let film = group.media("Original Media/talk.mov"), inside = group.clip("Inside", media: film, from: 12, seconds: 4)
            let held = group.holding(kind, "Both", [inside], seconds: 4)
            let copy = group.timeline([held], seconds: 4)
            expect(read(copy) == "“Both” is a compound, multicam or synced clip. Open it and caption the clip inside.", "\(kind): \(read(copy))")
        }
        // An audition is captioned as the clip it shows. Until 3.4.2: “” is a compound, multicam or synced clip.
        var several = ClipFixture()
        let one = several.media("Original Media/talk.mov"), two = several.media("Original Media/other.mov")
        let takes = [several.clip("Talk", media: one, from: 12, seconds: 4), several.clip("Other", media: two, from: 3, seconds: 4)]
        let audition = several.audition(takes)
        let auditionCopy = several.timeline([audition], seconds: 4)
        expect(read(auditionCopy) == "Talk Original Media/talk.mov 12.00 100", "an audition: \(read(auditionCopy))")

        // Footage of nearly the project's frame rate is fitted to it, and the clip's clock with it, from timecode zero on. The first is a
        // real clip, with its numbers: it was laid in 14.99 s into its file, and Final Cut had it begin on the frame before that.
        for (name, ticked, origin, clock, wanted) in [("60 converted to 59.94", true, 1960.05, 1977.0, "14.97"), ("59.94 converted to 60", true, 3726.79, 3724.05, "0.98"), ("25 converted to 24", true, 36000, 37501.0417, "1.00"),
                                                      ("23.98 converted to 25", true, 12789.902, 12267, "1.00"), ("120 converted to 119.88", true, 12777.025, 12790.8083, "1.01"), ("60 umgewandelt in 59,94", true, 1960.05, 1977.0, "14.97"),
                                                      ("60 converted to 59.94", false, 1960.05, 1977.0, "16.95"), ("", true, 1960.05, 1977.0, "16.95")] {
            var phone = ClipFixture()
            let film = phone.media("Original Media/talk.mov", origin: origin)
            let fitted = phone.clip("Talk", media: film, from: clock, seconds: 4, origin: origin, extra: ["unclippedStart": .string("\(Int64((origin * 6000).rounded()))/6000"), "videoEffects": phone.converted(name, ticked: ticked)])
            let copy = phone.timeline([fitted], seconds: 4)
            expect(read(copy) == "Talk Original Media/talk.mov \(wanted) 100", "\(ticked ? "" : "not ")“\(name)”: \(read(copy))")
            if name == "25 converted to 24", let clip = try? SourceClip(clipboard: copy) {
                // 4 s of the timeline are 3.84 s of the film, and a word spoken 2.4 s into those comes 2.5 s into the clip.
                let said = [SpokenWord(text: "So", start: clip.mediaStart + 0.48, end: clip.mediaStart + 0.72), SpokenWord(text: "there.", start: clip.mediaStart + 2.4, end: clip.mediaStart + 2.88)]
                let played = clip.played(said).map { [$0.start - clip.mediaStart, $0.end - clip.mediaStart].map { ($0 * 1000).rounded() / 1000 } }
                expect(abs(clip.mediaEnd - clip.mediaStart - 3.84) < 0.001 && played == [[0.5, 0.75], [2.5, 3]], "slowed down: \(played), \(clip.mediaEnd - clip.mediaStart) s of the film")
            }
        }

        // A clip at another speed. Final Cut keeps the speed as an effect with a map of times, and gives the clip's own times and
        // lengths in timeline time. Until 3.4.2 no such clip was noticed, and the caption came from another part of the recording.
        func timed(_ map: [(clip: Double, media: Double)]?, onPicture: Bool = false) -> String {
            var desk = ClipFixture()
            let film = desk.media("Original Media/talk.mov")
            let speed = map.map { desk.speed($0) }
            let plays = onPicture ? desk.filmed("Talk", media: film, from: 14, seconds: 2, speed: speed)
                                  : desk.clip("Talk", media: film, from: 14, seconds: 2, extra: speed.map { ["audioEffects": $0, "videoEffects": $0] } ?? [:])
            return read(desk.timeline([plays], seconds: 2))
        }
        let asRecorded = "Talk Original Media/talk.mov 14.00 50", refused = "“Talk” has a speed change. Captions need a clip at normal speed."
        expect(timed(nil) == asRecorded, "a clip nobody touched: \(timed(nil))")
        expect(timed([(0, 0), (40, 20)]) == refused, "a clip at half speed is refused: \(timed([(0, 0), (40, 20)]))")
        expect(timed([(0, 0), (10, 20)]) == refused, "a clip at twice the speed is refused: \(timed([(0, 0), (10, 20)]))")
        expect(timed([(0, 20), (20, 0)]) == refused, "a clip played backwards is refused: \(timed([(0, 20), (20, 0)]))")
        expect(timed([(0, 0), (10, 5), (15, 15)]) == refused, "slow and then fast is refused, though it ends where it would have: \(timed([(0, 0), (10, 5), (15, 15)]))")
        // The effect stays on a clip that was put back to 100 %. Such a clip plays as recorded.
        expect(timed([(100, 7200), (120.95, 7220.95)]) == asRecorded, "a clip at 100 % is captioned: \(timed([(100, 7200), (120.95, 7220.95)]))")
        expect(timed([]) == asRecorded, "a map that says nothing changes nothing: \(timed([]))")
        // A clip that is sped up further on, cut before that: every piece keeps the map of the whole clip. This one plays as recorded.
        expect(timed([(0, 0), (16, 16), (20, 24)]) == asRecorded, "a speed change after the clip's end is not its own: \(timed([(0, 0), (16, 16), (20, 24)]))")
        expect(timed([(0, 0), (15.96, 15.96), (20, 24)]) == asRecorded, "nor is one that begins with its last frame: \(timed([(0, 0), (15.96, 15.96), (20, 24)]))")
        expect(timed([(0, 0), (15, 15), (20, 24)]) == refused, "one that begins inside it is: \(timed([(0, 0), (15, 15), (20, 24)]))")
        expect(timed([(0, 0), (5, 10), (30, 35)]) == refused, "and so is one before it, which moves it to another place in the recording: \(timed([(0, 0), (5, 10), (30, 35)]))")
        expect(timed([(0, 0), (40, 20)], onPicture: true) == asRecorded, "a slowed picture beside sound at its own speed is captioned: \(timed([(0, 0), (40, 20)], onPicture: true))")

        // A clip whose own file is out of reach is not captioned from another file of the same name. Cameras number their
        // files alike, so two events can each hold a C0001. A stand-in library, held open by this program as Final Cut holds
        // its own open.
        let desk = FileManager.default.temporaryDirectory.appendingPathComponent("caption-tests-\(UUID().uuidString)")
        func event(_ library: String, _ name: String, _ file: String, bytes: Int?) throws {
            let folder = desk.appendingPathComponent("\(library).fcpbundle/\(name)/Original Media")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // No bytes: a link to a drive that is not there.
            if let bytes { try Data(count: bytes).write(to: folder.appendingPathComponent(file)) }
            else { try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(file), withDestinationURL: desk.appendingPathComponent("no such drive/\(file)")) }
        }
        try event("One", "Monday", "C0001.MP4", bytes: nil)
        try event("One", "Tuesday", "C0001.MP4", bytes: 5000)
        try event("One", "Tuesday", "C0002.MP4", bytes: 6000)
        try event("Two", "Friday", "C0003.MP4", bytes: 7000)
        try event("Two", "Friday", "C0002.MP4", bytes: 8000)
        var held = [FileHandle]()
        for library in ["One", "Two"] {
            let settings = desk.appendingPathComponent("\(library).fcpbundle/Settings.plist")
            try PropertyListSerialization.data(fromPropertyList: ["libraryID": "id-\(library)"], format: .xml, options: 0).write(to: settings)
            held.append(try FileHandle(forReadingFrom: settings))
        }
        func found(_ file: String, in library: String?, size: Int64?) -> String {
            let url = MediaLocator.find(relativePath: "Original Media/\(file)", libraryID: library, fileSize: size, editor: getpid())
            return url.map { $0.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent } ?? "offline"
        }
        expect(found("C0001.MP4", in: "id-One", size: 123_456_789) == "offline", "the other event's file of that name is not taken: \(found("C0001.MP4", in: "id-One", size: 123_456_789))")
        expect(found("C0003.MP4", in: "id-One", size: 123_456_789) == "offline", "nor one from another library: \(found("C0003.MP4", in: "id-One", size: 123_456_789))")
        expect(found("C0001.MP4", in: "id-One", size: 5000) == "Tuesday", "the file of the right size is found: \(found("C0001.MP4", in: "id-One", size: 5000))")
        expect(found("C0002.MP4", in: "id-One", size: 8000) == "Friday", "also in another library: \(found("C0002.MP4", in: "id-One", size: 8000))")
        expect(found("C0002.MP4", in: "id-One", size: 6001) == "Tuesday", "the only file of that name in the clip's library may have changed its size: \(found("C0002.MP4", in: "id-One", size: 6001))")
        expect(found("C0002.MP4", in: "id-One", size: nil) == "Tuesday" && found("C0003.MP4", in: "id-One", size: nil) == "Friday", "with no size to go by, the clip's library first and then the others")
        expect(found("C0009.MP4", in: "id-One", size: 5000) == "offline", "a file that is nowhere is not found")
        for handle in held { try handle.close() }
        try FileManager.default.removeItem(at: desk)

        print(failures == 0 ? "All caption checks passed." : "\(failures) caption checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}

extension ClipFixture {
    /// The speed of a clip as Final Cut stores it: which moment of the recording plays at which moment of the clip's clock.
    mutating func speed(_ map: [(clip: Double, media: Double)]) -> Plist {
        let points = map.map { "<keypoint interpolation=\"18\" flags=\"128\">\n<time>\(Int64(($0.clip * 600).rounded())) 600 1 0</time>\n<value>\($0.media)</value>\n<inputTangentTime>0</inputTangentTime>\n</keypoint>\n" }.joined()
        let xml = "<parameter name=\"Retiming\" id=\"1\" factoryID=\"3\"><parameter name=\"Time Map\" id=\"1002\" factoryID=\"6\">\n<curve type=\"1\" default=\"0\" value=\"0\" round=\"0\">\n"
            + "<numberOfKeypoints>\(map.count)</numberOfKeypoints>\n\(points)</curve>\n</parameter>\n<parameter name=\"Speed\" id=\"1007\" factoryID=\"6\"><curve type=\"0\" default=\"100\" value=\"100\" round=\"0\"/></parameter></parameter>"
        let data = add(.data(Data(xml.utf8)))
        let effect = object("FFRetimingAudioEffect", ["displayName": .string("Retiming"), "channelData": data])
        return object("FFEffectStack", ["intrinsicEffects": list([effect])])
    }

    /// A clip whose picture and sound are pieces of their own, the sound hung on the picture. `speed` is the picture's.
    mutating func filmed(_ name: String, media: Plist, from: Double, seconds: Double, speed: Plist?) -> Plist {
        let sound = object("FFAnchoredMediaComponent", ["displayName": .string(name + " - a1"), "hasVideo": .bool(false), "hasAudio": .bool(true), "media": media, "clippedRange": Self.range(0, 600), "anchorPair": .string("{(0/1),(0/1)}")])
        var fields: [String: Plist] = ["displayName": .string(name + " - v1"), "hasVideo": .bool(true), "hasAudio": .bool(false), "media": media, "clippedRange": Self.range(0, 600), "anchoredItems": list([sound])]
        if let speed { fields["effectStack"] = speed }
        let picture = object("FFAnchoredMediaComponent", fields)
        return object("FFAnchoredCollection", ["displayName": .string(name), "persistentID": .string("id-" + name), "clippedRange": Self.range(from, seconds), "unclippedStart": .string("0/1"), "containedItems": list([picture])])
    }
}
