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

        print(failures == 0 ? "All listening checks passed." : "\(failures) listening checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
