import Foundation

/// The helper's name, the one it had before, and where it keeps its things.
///
/// Until 3.5.2 it was called FCP Audio Master. The user had the page on GitHub renamed on 2026-12-23, and everything else two days later.
/// Only the bundle identifier stays what it was from the beginning: the Accessibility permission, the settings, the shortcuts of the
/// commands and the updates all hang on it.
enum Toolkit {
    static let name = "FCP Toolkit", formerName = "FCP Audio Master"
    static let identifier = "com.channelramble.sf-outline-captions.quotes"
    /// What the program inside the app was called. A second one of that name is in there still (Helper/Former/FCPAudioMaster.c).
    static let formerProgram = "FCPAudioMaster"

    // MARK: Where things are kept

    enum Part: String, CaseIterable {
        /// The speech model, the records Undo uses, the picks of edits, the editor's own rules, the tone for bleeps, and an update while it waits.
        case support = "Application Support"
        /// What was heard in raw footage.
        case caches = "Caches"
        case log = "Logs"

        fileprivate func named(_ name: String, in library: URL) -> URL {
            library.appendingPathComponent(rawValue, isDirectory: true).appendingPathComponent(self == .log ? name + ".log" : name, isDirectory: self != .log)
        }
    }

    private static var library: URL { FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0] }

    static var support: URL { place(.support) }
    static var caches: URL { place(.caches) }
    static var log: URL { place(.log) }

    /// The place with today's name. Where there is only the one with the former name, because nothing was carried over yet (`moveIn`) or it
    /// could not be, everything is in that one, and that one it is.
    static func place(_ part: Part, in library: URL = Toolkit.library) -> URL {
        let now = part.named(name, in: library), before = part.named(formerName, in: library), files = FileManager.default
        return !files.fileExists(atPath: now.path) && files.fileExists(atPath: before.path) ? before : now
    }

    // MARK: Moving in

    /// Carries over what was kept under the former name, once: the folders and the log get today's name with everything that is in them.
    /// That is one step for each, however large the speech model is.
    ///
    /// Only the installed helper does this, when it is started to do something (`FCPToolkit.main`), and never when it is asked `--check`: an
    /// older version that has just fetched this one asks that, and is itself at work in the folder with the former name.
    ///
    /// In Application Support a link with the former name stays behind. Projects with a bleep play `Bleep.wav` from there, and an older
    /// version that is started once more finds everything in its place and does not begin a second folder.
    static func moveIn(in library: URL = Toolkit.library) {
        for part in Part.allCases {
            let new = part.named(name, in: library)
            // Before 2.2 the helper was called SF Outline Captions.
            for former in part == .support ? [formerName, "SF Outline Captions"] : [formerName] {
                let old = part.named(former, in: library)
                // Nothing there, or the link an earlier move has left. A folder the editor keeps elsewhere is a link too: that one gets the new name.
                guard let kind = kind(old), !(kind == .typeSymbolicLink && points(old, to: new)) else { continue }
                if renamex_np(old.path, new.path, UInt32(RENAME_EXCL)) != 0 {
                    let why = errno
                    guard why == EEXIST else {
                        CaptionLog.note("“\(former)” in \(part.rawValue) could not be renamed (\(String(cString: strerror(why)))) and is used as it is")
                        continue
                    }
                    // There is one with today's name as well: an older version was put back for a while.
                    if part == .support { merge(old, into: new) } else { try? FileManager.default.removeItem(at: old) }
                }
                if part == .support, former == formerName { symlink(name, old.path) }
            }
        }
    }

    private static func kind(_ file: URL) -> FileAttributeType? { (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType }

    private static func points(_ link: URL, to file: URL) -> Bool {
        guard let end = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return false }
        return URL(fileURLWithPath: end, relativeTo: link.deletingLastPathComponent()).standardizedFileURL.path == file.standardizedFileURL.path
    }

    /// Puts into the second folder what only the first one has. What is in both stays where it is: nothing is ever written over.
    private static func merge(_ old: URL, into new: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: old.path)) ?? [] {
            let one = old.appendingPathComponent(name), other = new.appendingPathComponent(name)
            if renamex_np(one.path, other.path, UInt32(RENAME_EXCL)) == 0 { continue }
            if kind(one) == .typeDirectory, kind(other) == .typeDirectory { merge(one, into: other) } else if name == ".DS_Store" { unlink(one.path) }
        }
        // Goes only when nothing is left in it.
        rmdir(old.path)
    }
}
