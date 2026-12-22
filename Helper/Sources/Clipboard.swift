import AppKit

/// Everything on the general clipboard, so it can be put back after the helper borrows it.
struct ClipboardSnapshot {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]

    init(_ pasteboard: NSPasteboard = .general) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    func restore(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let copies = items.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        if !copies.isEmpty { pasteboard.writeObjects(copies) }
    }
}

/// The clipboard while the helper borrows it to copy and paste through Final Cut.
///
/// Only the latest loan counts. A caption that was given up on can still be unwinding, or come back much later, when the
/// next command has already begun. It used to put "its" clipboard back then, in the middle of the newer command's copy
/// or paste: an older clip on the clipboard could be captioned or pasted in place of the right one. And the newer command
/// took the borrowed clip for what the editor had copied. Now what was on the clipboard before the first loan is kept
/// until the last one ends, and an overtaken loan ends without a sound.
@MainActor
final class ClipboardLoan {
    static let shared = ClipboardLoan(.general)

    private let pasteboard: NSPasteboard
    private var saved: ClipboardSnapshot?
    private var latest = 0

    init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    /// Borrows the clipboard. Pass what this returns to `end`.
    func begin() -> Int {
        latest += 1
        if saved == nil { saved = ClipboardSnapshot(pasteboard) }
        return latest
    }

    /// The same for a caption, which is not lent the clipboard once it has been given up on.
    func borrow() throws -> Int {
        try Task.checkCancellation()
        return begin()
    }

    /// Puts back what was there, unless a later loan has taken over.
    func end(_ loan: Int) {
        guard loan == latest, let before = saved else { return }
        saved = nil
        // A balance takes minutes. Something on the clipboard that is not Final Cut's was copied by the editor in
        // another app meanwhile: it is newer than what was there before, and stays.
        let types = pasteboard.types ?? []
        guard types.isEmpty || types.contains(NSPasteboard.PasteboardType(finalCutClipboardType)) else { return }
        before.restore(to: pasteboard)
    }
}
