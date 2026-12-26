import AppKit

/// Checks for the part of the app that starts a caption, waits for it and gives up on it (`CaptionService` in Main.swift).
/// A caption itself needs Final Cut, so a stand-in takes the place of `CaptionWorkflow`, and one of `Notice`, so that nothing
/// is shown. HOME is set because the app writes a log. Its settings are not kept. It takes about half a minute.
/// Run: mkdir -p /tmp/service-tests && sed 's/^@main struct/struct/' Helper/Sources/Main.swift > /tmp/service-tests/App.swift && swiftc -parse-as-library -swift-version 5 $(ls Helper/Sources/*.swift | grep -v -e /Main.swift -e /Notice.swift -e /Workflow.swift) /tmp/service-tests/App.swift tests/CaptionServiceTests.swift -o /tmp/service-tests/caption-service-tests && HOME=/tmp/service-tests CFFIXED_USER_HOME=/tmp/service-tests /tmp/service-tests/caption-service-tests
@MainActor final class Notice {
    static var said = [String]()
    /// Whether the last message goes by itself.
    static var passing = false
    var isShowing: Bool { false }
    func show(_ message: String, lasting seconds: TimeInterval? = nil) { Self.said.append(message); Self.passing = seconds != nil }
    func hide() {}
}

@MainActor struct CaptionWorkflow {
    static var runs = 0
    static var work: (CaptionWorkflow) async throws -> String = { _ in "Added" }
    var status: (String) -> Void = { _ in }
    var rehearsal: URL?
    var again = false
    var onlyProject: String?
    var limit = CaptionLimit()
    var limited: (CaptionLimit) -> Void = { _ in }
    func run() async throws -> String { Self.runs += 1; return try await Self.work(self) }
}

/// The helper quits when it has nothing to do. That would end the checks, and look as if all had passed. Here it is counted.
final class Host: NSObject, NSApplicationDelegate {
    static var quits = 0
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { Self.quits += 1; return .terminateCancel }
}

@main struct CaptionServiceTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message)") }
    }

    @MainActor static func main() async throws {
        guard NSHomeDirectory().hasPrefix("/tmp") || NSHomeDirectory().hasPrefix("/private/tmp") else { print("Set HOME and CFFIXED_USER_HOME to a folder in /tmp first."); exit(2) }
        // The helper notes its last message in its settings, and macOS keeps those of a program like this one in the real home
        // folder, whatever HOME says. Up to 3.4.2 these checks left an empty file there.
        if let write = class_getInstanceMethod(UserDefaults.self, NSSelectorFromString("setObject:forKey:")) {
            let nothing: @convention(block) (AnyObject, AnyObject?, NSString) -> Void = { _, _, _ in }
            method_setImplementation(write, imp_implementationWithBlock(nothing))
        }
        let service = CaptionService(), host = Host()
        NSApplication.shared.delegate = host
        let current = CaptionService.probe(["--check"]), former = CaptionService.probe(["--check", "--formerly"])
        expect(current?.hasPrefix(Toolkit.name + " ") == true && former?.hasPrefix(Toolkit.formerName + " ") == true, "both diagnostic names work without starting the service")
        expect(CaptionService.probe(["--check", "--status", "output"]) == nil && CaptionService.probe([]) == nil, "the probe does not swallow other commands")
        func press(_ service: CaptionService = service) { service.quoteCaptions(NSPasteboard.withUniqueName(), userData: nil, error: AutoreleasingUnsafeMutablePointer(UnsafeMutablePointer<NSString?>.allocate(capacity: 1))) }
        func wait(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        /// A caption that takes `seconds`, begun `ago` seconds in the past, on a clip of a given length.
        func caption(_ seconds: Double, ago: Double = 0, clip: Double = 5) -> (CaptionWorkflow) async throws -> String {
            { workflow in
                var limit = CaptionLimit(began: Date().addingTimeInterval(-ago))
                limit.clip = clip
                workflow.limited(limit)
                try await wait(seconds)
                return "Added \(seconds)"
            }
        }

        CaptionWorkflow.work = caption(0.1)
        press()
        try await wait(0.4)
        expect(Notice.said == ["Added 0.1"], "a caption is made: \(Notice.said)")

        // A caption at its limit is given up on, says so, and does not report any more. The next one is made.
        Notice.said = []
        CaptionWorkflow.work = caption(1.5, ago: 45.3)
        press()
        try await wait(0.9)
        expect(Notice.said == ["Captioning took too long and was stopped. Press ⇧⌘J to try again."], "given up on at 45 seconds and a little: \(Notice.said)")
        CaptionWorkflow.work = caption(0.1)
        press()
        try await wait(1)
        expect(Notice.said.dropFirst() == ["Added 0.1"], "and the next is made: \(Notice.said)")

        // A caption of a long clip has more time. Until 3.4.2 it was given up on at 45 seconds like any other.
        Notice.said = []
        CaptionWorkflow.work = caption(1.2, ago: 45.3, clip: 600)
        press()
        try await wait(0.8)
        expect(Notice.said.isEmpty, "a long clip's caption goes on after 45 seconds: \(Notice.said)")
        try await wait(0.8)
        expect(Notice.said == ["Added 1.2"], "and it is made: \(Notice.said)")

        // A second press waits for a caption that has just begun, and takes the place of one that is eight seconds old. On a
        // long clip a caption of that age is getting on well, and is left to it.
        for (ago, clip, said, runs) in [(0.0, 5.0, ["Still captioning. One moment.", "Added 0.5"], 1), (9.0, 5, ["Added 0.1"], 2), (9.0, 600, ["Still captioning. One moment.", "Added 0.5"], 1)] {
            Notice.said = []
            let before = CaptionWorkflow.runs
            CaptionWorkflow.work = caption(0.5, ago: ago, clip: clip)
            press()
            try await wait(0.2)
            CaptionWorkflow.work = caption(0.1)
            press()
            try await wait(0.8)
            expect(Notice.said == said && CaptionWorkflow.runs - before == runs, "a second press after \(ago) s on a clip of \(clip) s: \(Notice.said), \(CaptionWorkflow.runs - before) runs")
        }

        // The first caption in a language waits for Apple's speech model. Neither the limit nor a second press ends that wait.
        Notice.said = []
        CaptionWorkflow.work = { workflow in
            var limit = CaptionLimit(began: Date().addingTimeInterval(-42.5))
            workflow.limited(limit)
            _ = try await SpeechModel.fetch(progress: { 0 }, waiting: { waiting in
                if waiting { limit.pause() } else { limit.resume() }
                workflow.limited(limit)
                workflow.status(waiting ? SpeechModel.notice : "Captioning…")
            }) { try await wait(4) }
            try await wait(0.3)
            return "Added"
        }
        let runs = CaptionWorkflow.runs
        press()
        // Without the wait the limit would come after two and a half seconds.
        try await wait(3)
        press()
        expect(Notice.said == [SpeechModel.notice, SpeechModel.notice] && !Notice.passing && CaptionWorkflow.runs == runs + 1, "a second press says the same and does not start over: \(Notice.said), \(CaptionWorkflow.runs - runs) runs")
        expect(SpeechModel.notice.contains("Apple's speech model") && SpeechModel.notice.contains("once") && SpeechModel.notice.contains("minutes"), "it says what is fetched, that it is once, and that it takes minutes")
        try await wait(2.5)
        expect(Notice.said.dropFirst(2) == ["Captioning…", "Added"], "and the caption is made when the model is there: \(Notice.said)")

        // The system stopped handing out sound. No command would come back in this program, so the next one is for a new helper, and
        // this one goes: at once when it is asked for something, and otherwise when its message has been read.
        Notice.said = []
        CaptionWorkflow.work = { _ in SoundReader.isStuck = true; throw SoundReader.Standstill() }
        press()
        try await wait(0.4)
        expect(Notice.said == ["macOS stopped handing out sound, so nothing was changed. Choose the command again."], "a caption without sound: \(Notice.said)")
        let begun = CaptionWorkflow.runs
        CaptionWorkflow.work = caption(0.1)
        press()
        expect(Notice.said.dropFirst() == ["FCP Toolkit has to restart. Choose the command again in a few seconds."] && CaptionWorkflow.runs == begun, "the next one waits for a new helper: \(Notice.said)")
        expect(Host.quits == 0, "the message can still be read")
        try await wait(3.5)
        expect(Host.quits == 1, "the helper goes to make room for a new one: \(Host.quits)")
        SoundReader.isStuck = false
        let left = CaptionService()
        CaptionWorkflow.work = { _ in SoundReader.isStuck = true; throw SoundReader.Standstill() }
        press(left)
        try await wait(9)
        expect(Host.quits == 1, "nobody chooses anything any more, and the message can be read: \(Host.quits)")
        try await wait(4)
        expect(Host.quits == 2, "then it goes by itself: \(Host.quits)")
        // A caption whose sound does not come is at its own limit first. What it leaves behind would hold up the next one too.
        SoundReader.isStuck = false
        Notice.said = []
        let held = CaptionService()
        CaptionWorkflow.work = { workflow in
            workflow.limited(CaptionLimit(began: Date().addingTimeInterval(-44.7)))
            return await SoundReader.apart { _ in Thread.sleep(forTimeInterval: 3); return "Added" } ?? "Stopped."
        }
        press(held)
        try await wait(1)
        press(held)
        expect(Notice.said == ["Captioning took too long and was stopped. Press ⇧⌘J to try again.", "FCP Toolkit has to restart. Choose the command again in a few seconds."], "a caption at its limit that still waits for its sound: \(Notice.said)")
        try await wait(3.5)
        expect(Host.quits == 3, "the helper makes room for a new one: \(Host.quits)")
        expect(CFPreferencesCopyValue("lastStatus" as CFString, kCFPreferencesCurrentApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) == nil, "these checks leave no settings behind")

        print(failures == 0 ? "All caption service checks passed." : "\(failures) caption service checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
