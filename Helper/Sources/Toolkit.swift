import Foundation

/// The helper's name, the one it had before, and where it keeps its things.
///
/// Until 3.5.2 it was called FCP Audio Master. The user had the page on GitHub renamed on 2026-12-23, and everything else two days later.
/// Only the bundle identifier stays what it was from the beginning: the Accessibility permission, the settings, the shortcuts of the
/// commands and the updates all hang on it.
enum Toolkit {
    static let name = "FCP Toolkit", formerName = "FCP Audio Master"
    static let identifier = "com.channelramble.sf-outline-captions.quotes"

    // MARK: Where things are kept

    enum Part: String, CaseIterable {
        /// The speech model, the records Undo uses, the picks of edits, the editor's own rules, the tone for bleeps, and an update while it waits.
        case support = "Application Support"
        /// What was heard in raw footage.
        case caches = "Caches"
        case log = "Logs"

        /// Without a slash at the end, also for a folder: with one, a link would be followed where the link itself is meant.
        fileprivate func named(_ name: String, in library: URL) -> URL {
            library.appendingPathComponent(rawValue, isDirectory: true).appendingPathComponent(self == .log ? name + ".log" : name, isDirectory: false)
        }
    }

    private static var library: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0] }

    static var support: URL { place(.support) }
    static var caches: URL { place(.caches) }
    static var log: URL { place(.log) }

    /// The former name decides, as long as something of its own is there: nothing was carried over yet (`moveIn`), or it could not be. Then
    /// that is the place, and everything is used there. Otherwise it is the one with today's name.
    static func place(_ part: Part, in library: URL = Toolkit.library) -> URL {
        let now = part.named(name, in: library), before = part.named(formerName, in: library)
        return kind(before) == nil || isOurs(before) ? now : before
    }

    // MARK: Moving in

    /// Carries over what was kept under the former name, once: the folders and the log get today's name with everything that is in them.
    /// Nothing is copied, however large the speech model is.
    ///
    /// Only the installed helper does this, when it is started to do something (`FCPToolkit.main`), and never when it is asked `--check`: an
    /// older version that has just fetched this one asks that, and is itself at work in the folder with the former name.
    ///
    /// In Application Support a link with the former name stays behind. Projects with a bleep play `Bleep.wav` from there, and an older
    /// version that is started once more finds everything in its place and does not begin a second folder. So the link is made first, under
    /// today's name, and then the two change places in one step: there is no moment at which the former name leads nowhere, wherever this
    /// is cut off. A drive that cannot do that keeps the former name, and everything is used there.
    static func moveIn(in library: URL = Toolkit.library) {
        let files = FileManager.default, former = Part.support.named(formerName, in: library), today = Part.support.named(name, in: library)
        // One at a time: a second copy that changed the two names as well would change them back.
        let gate = open(former.deletingLastPathComponent().path, O_RDONLY)
        defer { if gate >= 0 { close(gate) } }
        guard gate >= 0, flock(gate, LOCK_EX | LOCK_NB) == 0 else { return }
        for part in [Part.caches, .log] {
            let old = part.named(formerName, in: library), new = part.named(name, in: library)
            // Both can be made again. Where there are two, today's stays.
            if renamex_np(old.path, new.path, UInt32(RENAME_EXCL)) != 0, errno == EEXIST { try? files.removeItem(at: old) }
        }
        // Before 2.2 the helper was called SF Outline Captions.
        if kind(former) == nil { _ = renamex_np(Part.support.named("SF Outline Captions", in: library).path, today.path, UInt32(RENAME_EXCL)) }
        guard let was = kind(former), !isOurs(former), files.isWritableFile(atPath: former.deletingLastPathComponent().path),
              (try? library.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]))?.volumeSupportsSwapRenaming == true else { return }
        var goal = today
        if kind(today) == .typeDirectory, was == .typeDirectory {
            // There are both: an older version was put back for a while. What today's folder lacks goes into it, nothing is written over, and
            // what is left of the former one is kept inside it.
            try? files.removeItem(at: former.appendingPathComponent("update"))
            merge(former, into: today)
            goal = today.appendingPathComponent("\(formerName) \(UUID().uuidString.prefix(4))", isDirectory: false)
        } else if kind(today) != nil, !isOurs(today) {
            // A link or a file of the editor's own. Everything is used where it is.
            return
        }
        symlink(name, goal.path)
        guard renamex_np(former.path, goal.path, UInt32(RENAME_SWAP)) == 0 else {
            CaptionLog.note("“\(formerName)” could not be renamed (\(String(cString: strerror(errno)))) and is used as it is")
            if isOurs(goal) { unlink(goal.path) }
            return
        }
        // Goes only when nothing is left in it.
        if goal != today { rmdir(goal.path) }
    }

    private static func kind(_ file: URL) -> FileAttributeType? { (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType }

    /// Whether it is a link of `moveIn`: that says today's name and nothing else. The editor's own link to a folder elsewhere is none.
    private static func isOurs(_ file: URL) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == name }

    /// Puts into the second folder what only the first one has. What is in both stays where it is.
    private static func merge(_ old: URL, into new: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: old.path)) ?? [] {
            let one = old.appendingPathComponent(name, isDirectory: false), other = new.appendingPathComponent(name, isDirectory: false)
            if renamex_np(one.path, other.path, UInt32(RENAME_EXCL)) == 0 { continue }
            if kind(one) == .typeDirectory, kind(other) == .typeDirectory {
                merge(one, into: other)
                rmdir(one.path)
            } else if name == ".DS_Store" { unlink(one.path) }
        }
    }
}
