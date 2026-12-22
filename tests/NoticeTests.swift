import AppKit

/// Checks that the helper's on-screen message goes away by itself after a final result, and stays for progress.
/// It shows a small message at the bottom of this Mac's screen for a few seconds while it runs.
@main struct NoticeTests {
    @MainActor static func main() async {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        var failures = 0
        func expect(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAILED: \(message)") } }
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        let notice = Notice()
        expect(!notice.isShowing, "nothing shows before the first message")
        notice.show("Notice test: a result", lasting: 0.6)
        expect(notice.isShowing, "a result shows")
        await wait(1.0)
        expect(!notice.isShowing, "a result goes away after its time")
        notice.show("Notice test: progress")
        await wait(1.0)
        expect(notice.isShowing, "a progress message stays")
        notice.show("Notice test: a result", lasting: 0.6)
        notice.show("Notice test: progress again")
        await wait(1.0)
        expect(notice.isShowing, "a progress message after a result is not taken off by the result's timer")
        notice.show("Notice test: done", lasting: 0.4)
        await wait(0.8)
        expect(!notice.isShowing, "and the last result goes away")
        // While one of the helper's windows is up the main thread is inside it, and only the run loop's modal mode turns.
        func modal(_ seconds: Double) {
            let end = Date() + seconds
            while Date() < end { RunLoop.main.run(mode: .modalPanel, before: end) }
        }
        notice.show("Notice test: beside a window", lasting: 0.4)
        modal(0.9)
        expect(!notice.isShowing, "a result goes away while a window is up too")
        notice.hide()
        print(failures == 0 ? "All notice checks passed." : "\(failures) notice checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
