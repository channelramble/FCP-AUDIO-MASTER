import Foundation

@main struct CaptionRecoveryTests {
    static func main() {
        let suite = "com.channelramble.sf-outline.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let project = captionFingerprint("Project A")
        let source = captionFingerprint(project, "AV-Clip: Same name", "00:03:59:49", "00:04:00:31")
        let other = captionFingerprint(captionFingerprint("Project B"), "AV-Clip: Same name", "00:03:59:49", "00:04:00:31")
        let original = captionFingerprint("already on timeline")
        let new = captionFingerprint("newly transcribed cue")
        let later = captionFingerprint("other title added later")
        let start = CaptionRecovery(defaults:defaults)
        start.save(CaptionReceipt(project:project, source:source, before:[original]))

        let reopened = CaptionRecovery(defaults:defaults)
        precondition(reopened.receipts[other] == nil)
        var receipt = reopened.receipts[source]!
        precondition(!receipt.finished && receipt.candidates(from:[original, new]) == [new])
        receipt.titles = [new]
        reopened.save(receipt)

        let resumed = CaptionRecovery(defaults:defaults)
        receipt = resumed.receipts[source]!
        precondition(receipt.candidates(from:[original, new, later]) == [new])
        receipt.finished = true
        resumed.save(receipt)
        let complete = CaptionRecovery(defaults:defaults)
        precondition(complete.receipts[source]!.finished)
        precondition(complete.receipts[source]!.candidates(from:[original, new]) == [new])
        precondition(complete.receipts[source]!.candidates(from:[original]).isEmpty)
        complete.discard(source)
        precondition(CaptionRecovery(defaults:defaults).receipts.isEmpty)
        precondition(captionFingerprint("a","bc") != captionFingerprint("ab","c"))
        print("Passed recovery checks for project changes, relaunches, retries and title isolation.")
    }
}
