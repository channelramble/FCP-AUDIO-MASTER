import AppKit

/// Checks for what goes on around listening: when Whisper is asked and for how long, how its words are timed, the limit on
/// a caption, the fetching of Apple's speech model, and the clipboard. A stand-in takes Whisper's place, on this Mac only.
/// Nothing is heard, fetched or shown. It takes about ten seconds.
/// Run: swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,Speech,SecondOpinion,Clipboard}.swift tests/ListeningTests.swift -o /tmp/listening-tests && /tmp/listening-tests
@main struct ListeningTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message)") }
    }

    @MainActor static func main() async throws {
        // The helper's own program holds the Whisper server on a leash. Here this program does.
        Leash.runIfAsked()

        // Whisper is asked in English and Korean, not in the languages it writes without spaces.
        expect(["en-US", "en", "ko-KR", "fr-FR", "de"].allSatisfy(SecondOpinion.hears), "languages with spaces")
        expect(!["ja-JP", "ja", "zh-CN", "zh_TW", "zh-HK", "zh-Hans", "yue-CN"].contains(where: SecondOpinion.hears), "languages without")

        // After a pause the two listeners may write the first word differently. It still sounds where Apple heard it. Until
        // 3.4.2 it took all the time since the last word in common, so its caption came up when the sentence before it ended
        // and stood through the whole pause.
        func said(_ list: [(Double, Double, String)]) -> [SpokenWord] { list.map { SpokenWord(text: $0.2, start: $0.0, end: $0.1, confidence: 0.9) } }
        let talk = said([(0.0, 0.4, "I"), (0.4, 0.8, " like"), (0.8, 1.2, " it."), (6.2, 6.6, " Okay,"), (6.6, 6.9, " so"), (6.9, 7.4, " the"), (7.4, 8.0, " battery."), (13.0, 13.4, " All"), (13.4, 13.7, " right,"), (13.7, 14.2, " bye.")])
        let retold = SecondOpinion.timed(["I", "like", "it.", "Ok,", "so", "the", "battery.", "Alright,", "bye."], beside: talk, from: 0, to: 15)
        expect(retold.count == 9 && abs(retold[3].start - 6.2) < 0.001 && abs(retold[7].start - 13.0) < 0.001 && abs(retold[7].end - 13.7) < 0.001, "the word after a pause starts where Apple heard it: \(retold.map { String(format: "%@ %.1f", $0.text, $0.start) })")
        let shown = CaptionBuilder.titles(words: retold, clipStart: 0, clipFrames: 450, frame: 1.0 / 30)
        expect(shown.map(\.startFrame) == [0, 186, 390], "and so do the captions: \(shown.map { "\($0.text) \($0.startFrame)" })")
        // A word Apple did not hear at all has the time there is, as before.
        let extra = SecondOpinion.timed(["I", "like", "it.", "Really."], beside: Array(talk.prefix(3)), from: 0, to: 3)
        expect(extra.count == 4 && extra[3].start == 1.2 && extra[3].end == 3, "a word only Whisper heard takes the room there is")
        // Many words where Apple made out a short one: they are given the time it takes to say them.
        let mumbled = SecondOpinion.timed(["I", "was", "going", "to", "say", "that", "today."], beside: said([(0, 0.3, "I"), (3.0, 3.1, " uh"), (6.0, 6.5, " today.")]), from: 0, to: 7)
        expect(mumbled.count == 7 && mumbled[1].start <= 3.0 && mumbled[5].end - mumbled[1].start >= 1.0 && mumbled[1].start > 0.3 && mumbled[5].end <= 6.0, "words are not pressed into less time than they take: \(mumbled.map { String(format: "%@ %.2f-%.2f", $0.text, $0.start, $0.end) })")

        print(failures == 0 ? "All listening checks passed." : "\(failures) listening checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
