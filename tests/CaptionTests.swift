import Foundation

/// Checks for the parts of the helper that do not need Final Cut Pro.
/// Run: swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions}.swift tests/CaptionTests.swift -o /tmp/caption-tests && /tmp/caption-tests Helper/Resources/ConnectedTitle.plist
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

        // A long sentence is split near its middle, and silence starts a new caption.
        let sentence = words([(0.0, 0.2, "yeah,"), (0.2, 0.4, "hi,"), (0.4, 0.5, "I"), (0.5, 0.7, "just"), (0.7, 0.9, "want"), (0.9, 1.0, "to"),
                              (1.0, 1.2, "ring"), (1.2, 1.4, "this"), (1.4, 1.6, "up,"), (1.6, 2.0, "please."), (4.0, 4.3, "okay")])
        let split = CaptionBuilder.titles(words: sentence, clipStart: 0, clipFrames: 300, frame: frame)
        expect(split.count == 3 && split.allSatisfy { $0.text.count <= CaptionBuilder.maxCharacters + 2 }, "split: \(split.map(\.text))")
        expect(split.first?.text.hasPrefix("\"Yeah,") == true, "first caption is capitalized: \(split.first?.text ?? "")")
        expect(split.last?.text == "\"okay\"", "pause starts a caption: \(split.last?.text ?? "")")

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

        print(failures == 0 ? "All caption checks passed." : "\(failures) caption checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
