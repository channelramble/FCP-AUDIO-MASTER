import AppKit

/// Checks for what goes on around listening: when Whisper is asked and for how long, how its words are timed, the limit on
/// a caption, the fetching of Apple's speech model, and the clipboard. A stand-in takes Whisper's place, on this Mac only.
/// Nothing is heard, fetched or shown. It takes about twenty seconds.
/// Run: swiftc -parse-as-library Helper/Sources/{BinaryPlist,KeyedArchive,ClipArchive,MediaLocator,TitleArchive,Captions,SoundReader,Speech,SecondOpinion,Clipboard}.swift tests/ListeningTests.swift -o /tmp/listening-tests && /tmp/listening-tests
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

        // A clip too long for one of Whisper's windows is heard in pieces, each cut in a pause. Until 3.4.2 it was heard whole,
        // and what was said across the border of two windows was lost.
        func pieces(_ heard: [SpokenWord], _ start: Double, _ end: Double) -> [(start: Double, end: Double)] { SecondOpinion.pieces(heard, from: start, to: end) }
        func row(_ count: Int, _ start: (Int) -> Double) -> [SpokenWord] { (0..<count).map { SpokenWord(text: "word\($0)", start: start($0), end: start($0) + 0.28, confidence: 0.9) } }
        expect(pieces([], 5, 33).count == 1, "a clip that fits in one window stays whole")
        let breaths = row(330) { Double($0) * 0.3 + Double($0 / 20) * 0.7 }     // twenty words, then a breath of 0.7 s
        for (what, words, end) in [("breaths", breaths, 111.0), ("no pause at all", row(400) { Double($0) * 0.3 }, 120.0),
                                   ("words that touch", (0..<480).map { SpokenWord(text: "word\($0)", start: Double($0) / 4, end: Double($0 + 1) / 4, confidence: 0.9) }, 120.0), ("nothing heard", [], 100.0), ("half a second too long", breaths, 28.5),
                                   ("a long silence", row(66) { Double($0) * 0.3 } + said([(75, 76, "Bye")]), 90.0)] {
            let cut = pieces(words, 0, end)
            expect(cut.first?.start == 0 && cut.last?.end == end && zip(cut, cut.dropFirst()).allSatisfy { $0.end == $1.start }, "\(what): the pieces cover the clip")
            expect(cut.allSatisfy { $0.end - $0.start <= 28.001 && $0.end - $0.start >= 6.9 }, "\(what): none is too long, and none is a scrap: \(cut)")
            expect(cut.dropLast().allSatisfy { piece in !words.contains { $0.start < piece.end && $0.end > piece.end } }, "\(what): no word is cut in two: \(cut)")
        }
        expect(pieces(breaths, 0, 111).dropLast().allSatisfy { piece in !breaths.contains { $0.end > piece.end - 0.3 && $0.start < piece.end + 0.3 } }, "a breath is preferred to the gap between two words")

        // Whisper has something to say about silence, too. In English it says thanks, in other languages it mostly signs for the
        // subtitles it learned from.
        for line in ["Thank you.", "Thanks for watching!", "you", "Vielen Dank.", "Vielen Dank fürs Zuschauen!", "Untertitel der Amara.org-Community", "Untertitelung im Auftrag des ZDF, 2021", "Sous-titrage ST' 501", "Merci d’avoir regardé cette vidéo !",
                     "Sous-titres réalisés par la communauté d'Amara.org", "Subtítulos realizados por la comunidad de Amara.org", "Sottotitoli creati dalla comunità Amara.org", "Legendas pela comunidade Amara.org"] {
            expect(SecondOpinion.isPhantom(line.split(separator: " ").map(String.init)), "“\(line)” is what Whisper hears in silence")
        }
        for line in ["Thank you for the battery.", "Okay, so this is the camera.", "Danke dir.", "Der Akku ist leer.", "Merci.", "Regardez cette vidéo.", "Gracias.", "Say it again.", ""] {
            expect(!SecondOpinion.isPhantom(line.split(separator: " ").map(String.init)), "“\(line)” is a line like any other")
        }

        // The limit on a caption: 45 seconds, and 15 % of the clip's length once that is known. Whisper's share ends before it,
        // early enough to paste what Apple heard.
        var limit = CaptionLimit(), began = limit.began
        func after(_ date: Date?) -> Double { date.map { ($0.timeIntervalSince(began) * 10).rounded() / 10 } ?? -1 }
        expect(after(limit.ends) == 45, "before the clip is read: \(after(limit.ends)) s")
        limit.clip = 4
        expect(after(limit.ends) == 45.6 && (37...41).contains(after(limit.whisperEnds)), "a clip of a few seconds has the time it had: \(after(limit.ends)) s, \(after(limit.whisperEnds)) s for Whisper")
        limit.clip = 600
        expect(after(limit.ends) == 135 && (105...125).contains(after(limit.whisperEnds)), "a clip of ten minutes: \(after(limit.ends)) s, \(after(limit.whisperEnds)) s for Whisper")

        // Apple's speech model is fetched once, in a task of its own. Until 3.4.2 the caption that needed it fetched it, within
        // its 45 seconds, and giving up on the caption gave up on that too. macOS mostly has the model and is done at once.
        var fetches = 0, told = [Bool]()
        func fetch(_ seconds: Double, failing: Bool = false, told tell: @escaping (Bool) -> Void = { _ in }) -> Task<String, Never> {
            Task { @MainActor in
                do {
                    let ours = try await SpeechModel.fetch(progress: { 0 }, waiting: tell) {
                        fetches += 1
                        try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                        if failing { throw URLError(.notConnectedToInternet) }
                    }
                    return ours ? "fetched" : "waited"
                } catch { return error is CancellationError ? "given up" : error.localizedDescription }
            }
        }
        let quickly = await fetch(0.2) { told.append($0) }.value
        expect(quickly == "fetched" && told.isEmpty && !SpeechModel.isFetching, "a model that is there at once is not spoken of: \(quickly), \(told)")
        let one = fetch(3.5) { told.append($0) }, two = fetch(3.5)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        expect(fetches == 2 && told == [true] && SpeechModel.isFetching, "two captions, one fetch, and the first says so: \(fetches), \(told)")
        let left = Date()
        one.cancel()
        let first = await one.value
        expect(first == "given up" && Date().timeIntervalSince(left) < 0.5 && told == [true, false] && SpeechModel.isFetching, "a caption that is given up on leaves at once, and the model is still on its way: \(first), \(told)")
        let second = await two.value
        expect(second == "waited" && fetches == 2 && !SpeechModel.isFetching, "whoever waits on gets it: \(second), \(fetches)")
        let failed = await fetch(0.1, failing: true).value
        expect(failed == SpeechModel.failure && failed.contains("internet") && !SpeechModel.fault.isEmpty, "a fetch that fails says what to do: \(failed)")
        // One that stands still would keep every later caption waiting for good.
        SpeechModel.stall = 1
        let stuck = await fetch(60).value
        expect(stuck == SpeechModel.failure && !SpeechModel.isFetching, "a fetch that stands still is given up on: \(stuck)")
        let again = await fetch(0.1).value
        expect(again == "fetched" && fetches == 5, "and the next press begins a new one: \(again), \(fetches)")

        // While it is fetched no limit runs on the caption, and the time it took does not count afterwards.
        limit = CaptionLimit(began: Date().addingTimeInterval(-10))
        limit.pause()
        expect(limit.ends == nil, "no limit while the model is fetched")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        limit.resume()
        began = Date()
        expect((35.8...36.2).contains(after(limit.ends) + 1), "and the rest of it afterwards: \(after(limit.ends)) s")

        // The clipboard is borrowed twice, for the copy and for the paste, and not while listening. A caption that was given up on
        // does not borrow it any more.
        let board = NSPasteboard.withUniqueName(), clipType = NSPasteboard.PasteboardType(finalCutClipboardType), loans = ClipboardLoan(board)
        func put(_ text: String) { board.clearContents(); board.setString(text, forType: .string) }
        func putClip(_ name: String) { board.clearContents(); board.setData(Data(name.utf8), forType: clipType) }
        /// A caption's use of the clipboard, in the order of `CaptionWorkflow.run`: copy, listen, paste.
        func caption(_ name: String, listening seconds: Double) -> Task<String, Never> {
            Task { @MainActor in
                do {
                    let copy = try loans.borrow()
                    defer { loans.end(copy) }
                    putClip(name)
                    let read = board.data(forType: clipType).map { String(decoding: $0, as: UTF8.self) } ?? "nothing"
                    loans.end(copy)
                    // Listening does not stop when it is given up on.
                    let until = Date().addingTimeInterval(seconds)
                    while Date() < until { try? await Task.sleep(nanoseconds: 10_000_000); await Task.yield() }
                    let paste = try loans.borrow()
                    defer { loans.end(paste) }
                    putClip("captions for " + name)
                    return "pasted " + read
                } catch { return error is CancellationError ? "given up" : "\(error)" }
            }
        }
        put("the editor's")
        let calm = caption("one", listening: 0.3)
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(board.string(forType: .string) == "the editor's", "while it listens the editor's clipboard is in place")
        put("copied meanwhile")
        let calmly = await calm.value
        expect(calmly == "pasted one" && board.string(forType: .string) == "copied meanwhile", "and what is copied then stays: \(calmly), \(board.string(forType: .string) ?? "nothing")")
        let overtaken = caption("two", listening: 0.6)
        try await Task.sleep(nanoseconds: 100_000_000)
        overtaken.cancel()
        let newer = caption("three", listening: 0.2)
        let newest = await newer.value
        put("copied after")
        let old = await overtaken.value
        expect(newest == "pasted three" && old == "given up" && board.string(forType: .string) == "copied after", "a caption given up on leaves the clipboard alone: \(newest), \(old), \(board.string(forType: .string) ?? "nothing")")
        board.releaseGlobally()

        // Whisper that takes a minute. Until 3.4.2 the server had 40 seconds and the tool after it 40 more, and at 45 the caption
        // was given up on, Apple's words with it.
        let desk = FileManager.default.temporaryDirectory.appendingPathComponent("listening-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: desk, withIntermediateDirectories: true)
        let server = """
        #!/usr/bin/python3 -I
        import sys, time, os, json
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        here = os.path.dirname(os.path.abspath(sys.argv[0]))
        slow = float(open(os.path.join(here, "slow")).read())
        def heard():
            says = os.path.join(here, "says")
            return open(says, encoding="utf-8").read() if os.path.exists(says) else " Hello from Whisper."
        class Whisper(BaseHTTPRequestHandler):
            def log_message(self, *a): pass
            def answer(self, body):
                self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
            def do_GET(self): self.answer(b"ok")
            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"])); time.sleep(slow); self.answer(json.dumps({"text": heard()}).encode())
        ThreadingHTTPServer(("127.0.0.1", int(sys.argv[sys.argv.index("--port") + 1])), Whisper).serve_forever()
        """
        let tool = """
        #!/bin/zsh
        print x >> "${0:A:h}/asked"
        [[ $(<"${0:A:h}/slow") == 0 ]] || exec /bin/sleep $(<"${0:A:h}/slow")
        while (( $# )); do [[ "$1" == -of ]] && print -r -- '{"transcription":[{"text":" Hello from the tool."}]}' > "$2.json"; shift; done
        """
        for (name, text) in [("whisper-server", server), ("whisper-cli", tool), ("model.bin", "")] {
            try text.write(to: desk.appendingPathComponent(name), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: desk.appendingPathComponent(name).path)
        }
        func slow(_ seconds: Int) throws { try "\(seconds)".write(to: desk.appendingPathComponent("slow"), atomically: true, encoding: .utf8) }
        func asked() -> Bool { FileManager.default.fileExists(atPath: desk.appendingPathComponent("asked").path) }
        UserDefaults.standard.setVolatileDomain(["whisperTool": desk.appendingPathComponent("whisper-cli").path, "whisperModel": desk.appendingPathComponent("model.bin").path], forName: UserDefaults.argumentDomain)
        // One second of a plain tone in place of a clip. Nobody listens to it.
        let tone = (0..<16_000).map { Int16(8000 * sin(Double($0) / 12)) }
        let clip = try Transcriber.write(tone.withUnsafeBytes { Data($0) })
        func whisper(within seconds: Double) async -> (words: String?, seconds: Double) {
            let start = Date()
            let words = await SecondOpinion.words(beside: said([(0, 0.5, "Hello"), (0.5, 0.9, " there.")]), media: clip, from: 0, to: 1, language: "en-US", until: start.addingTimeInterval(seconds))
            return (words.map { $0.map(\.text).joined() }, Date().timeIntervalSince(start))
        }
        expect(SecondOpinion.available && WhisperServer.tool != nil, "the stand-in is taken for Whisper")
        try slow(0)
        let quick = await whisper(within: 20)
        expect(quick.words == "Hello from Whisper." && !asked(), "Whisper's words when it answers in time: \(quick)")
        // What it makes up where Apple heard nothing is no caption. Until 3.4.2 that was known of its English lines only. Where Apple
        // heard something, somebody may well say thanks, and a real sentence is believed either way.
        let says = desk.appendingPathComponent("says"), greeting = said([(0, 0.5, "Vielen"), (0.5, 0.9, " Tank.")])
        for (line, apple, wanted) in [("Untertitel der Amara.org-Community", [], nil), ("Merci d’avoir regardé cette vidéo !", [], nil), ("Thank you.", [], nil), ("Vielen Dank.", greeting, "Vielen Dank."), ("Der Akku ist leer.", [], "Der Akku ist leer.")] as [(String, [SpokenWord], String?)] {
            try line.write(to: says, atomically: true, encoding: .utf8)
            let words = await SecondOpinion.words(beside: apple, media: clip, from: 0, to: 1, language: "en-US", until: Date().addingTimeInterval(20))
            expect(words.map { $0.map(\.text).joined() } == wanted, "Whisper hears “\(line)” where Apple heard \(apple.count) words: \(words.map { $0.map(\.text).joined() } ?? "nothing")")
        }
        try FileManager.default.removeItem(at: says)
        WhisperServer.shared.stop()
        // A long clip: every piece is asked for by itself. One that Whisper has no time left for keeps Apple's words.
        let lengthy = try Transcriber.write((0..<(16_000 * 50)).map { Int16(8000 * sin(Double($0) / 12)) }.withUnsafeBytes { Data($0) })
        let greetings = said([(1, 1.5, "Good"), (1.5, 2, " morning."), (24, 25, " Hi."), (44, 44.5, " Good"), (44.5, 45, " night.")])
        func both(within seconds: Double) async -> String? {
            await SecondOpinion.words(beside: greetings, media: lengthy, from: 0, to: 50, language: "en-US", until: Date().addingTimeInterval(seconds))?.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        }
        let whole = await both(within: 20)
        expect(whole == "Hello from Whisper. Hello from Whisper.", "both pieces are heard: \(whole ?? "nothing")")
        try slow(3)
        WhisperServer.shared.stop()
        let half = await both(within: 6)
        expect(half == "Hello from Whisper. Good night.", "the piece there was no time for keeps Apple's words: \(half ?? "nothing")")
        WhisperServer.shared.stop()
        try FileManager.default.removeItem(at: lengthy)
        try slow(60)
        let late = await whisper(within: 5)
        expect(late.words == nil && (4.5...6.5).contains(late.seconds) && !asked(), "a server that does not answer is left at the deadline, and the tool is not begun then: \(late)")
        expect(!WhisperServer.shared.isRunning, "and the server is stopped, or the next caption would wait behind this one")
        try FileManager.default.removeItem(at: desk.appendingPathComponent("whisper-server"))
        let tooLate = await whisper(within: 6)
        expect(tooLate.words == nil && (5.5...7.5).contains(tooLate.seconds) && asked(), "nor is the tool waited for any longer: \(tooLate)")
        try slow(0)
        let byTool = await whisper(within: 20)
        expect(byTool.words == "Hello from the tool.", "the tool's words when it answers in time: \(byTool)")
        UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        try FileManager.default.removeItem(at: clip)
        try FileManager.default.removeItem(at: desk)

        print(failures == 0 ? "All listening checks passed." : "\(failures) listening checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
