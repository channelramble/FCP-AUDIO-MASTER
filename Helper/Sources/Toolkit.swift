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

        fileprivate var type: FileAttributeType { self == .log ? .typeRegular : .typeDirectory }

        /// A file where a folder is expected (or vice versa) is not this helper's to move or delete.
        fileprivate func recognizes(_ file: URL) -> Bool {
            let found = Toolkit.kind(file)
            return found == type || found == .typeSymbolicLink
        }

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
        return part.recognizes(before) && !isOurs(before) ? before : now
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
            guard part.recognizes(old) else { continue }
            // Both can be made again. Where there are two, today's stays. Do not remove a user-supplied link.
            if renamex_np(old.path, new.path, UInt32(RENAME_EXCL)) != 0, errno == EEXIST,
               kind(old) == part.type, kind(new) == part.type { try? files.removeItem(at: old) }
        }
        // Before 2.2 the helper was called SF Outline Captions. The installer can already have made today's
        // folder for the speech model. Keep that model and bring over the earlier Undo record as well.
        if !Part.support.recognizes(former) {
            let first = Part.support.named("SF Outline Captions", in: library)
            guard Part.support.recognizes(first) else { return }
            if renamex_np(first.path, today.path, UInt32(RENAME_EXCL)) != 0, kind(first) == .typeDirectory,
               kind(today) == .typeDirectory, prepare(first, into: today) {
                finish(first, into: today)
            }
            return
        }
        guard let was = kind(former), !isOurs(former), files.isWritableFile(atPath: former.deletingLastPathComponent().path),
              (try? library.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]))?.volumeSupportsSwapRenaming == true else { return }
        var goal = today
        if kind(today) == .typeDirectory, was == .typeDirectory {
            guard prepare(former, into: today) else { return }
            goal = today.appendingPathComponent("\(formerName) \(UUID().uuidString)", isDirectory: false)
        } else if kind(today) != nil, !isOurs(today) {
            // A link or a file of the editor's own. Everything is used where it is.
            return
        }
        // Today's name can already be the temporary link if a previous launch was interrupted.
        guard symlink(name, goal.path) == 0 || (goal == today && isOurs(today)) else { return }
        guard renamex_np(former.path, goal.path, UInt32(RENAME_SWAP)) == 0 else {
            CaptionLog.note("“\(formerName)” could not be renamed (\(String(cString: strerror(errno)))) and is used as it is")
            if isOurs(goal) { unlink(goal.path) }
            return
        }
        if goal != today {
            try? files.removeItem(at: goal.appendingPathComponent("update"))
            finish(goal, into: today)
        }
    }

    private static func kind(_ file: URL) -> FileAttributeType? { (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType }

    /// Whether it is a link of `moveIn`: that says today's name and nothing else. The editor's own link to a folder elsewhere is none.
    private static func isOurs(_ file: URL) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == name }

    /// A merge can change where a relative link points, or turn a link to the old model into a loop.
    /// Leave both folders in use if either sound depends on a link. For a model the installer may
    /// already have shared a hard link. Never read a gigabyte at startup to compare separate copies.
    private static func canMergeSounds(_ old: URL, _ new: URL) -> Bool {
        let files = FileManager.default
        let a = old.appendingPathComponent("Bleep.wav"), b = new.appendingPathComponent("Bleep.wav")
        guard [kind(a), kind(b)].allSatisfy({ $0 == nil || $0 == .typeRegular }) else { return false }
        if kind(a) != nil, kind(b) != nil, !files.contentsEqual(atPath: a.path, andPath: b.path) { return false }

        let roots = [old, new].map { $0.appendingPathComponent("models", isDirectory: false) }
        var seen: [String: (dev_t, ino_t)] = [:]
        for root in roots where kind(root) != nil {
            guard kind(root) == .typeDirectory, let names = try? files.contentsOfDirectory(atPath: root.path) else { return false }
            for name in names where name != ".DS_Store" {
                let file = root.appendingPathComponent(name, isDirectory: false)
                var info = stat()
                guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
                let identity = (info.st_dev, info.st_ino)
                if let other = seen.updateValue(identity, forKey: name.lowercased()), other != identity { return false }
            }
        }
        return true
    }

    /// Link missing files into the new tree before the swap. This costs no second copy of the model. In particular,
    /// if a subfolder is locked or the helper quits here, *all* the old paths still work until the next try.
    private static func prepare(_ old: URL, into new: URL, root: Bool = true) -> Bool {
        guard !root || canMergeSounds(old, new), let names = try? FileManager.default.contentsOfDirectory(atPath: old.path) else { return false }
        for name in names {
            if root && name == "update" { continue }
            let one = old.appendingPathComponent(name, isDirectory: false), other = new.appendingPathComponent(name, isDirectory: false)
            if kind(one) == .typeDirectory {
                if kind(other) == nil, mkdir(other.path, 0o700) != 0 { return false }
                guard kind(other) == .typeDirectory, prepare(one, into: other, root: false) else { return false }
            } else if kind(other) == nil {
                // Darwin link() follows symlinks. Link the item itself, never its target.
                guard linkat(AT_FDCWD, one.path, AT_FDCWD, other.path, 0) == 0 else { return false }
            }
        }
        return true
    }

    /// Only the old side of a hard link can go. A distinct file with the same name stays in the backup, as
    /// does anything written or replaced after the merge started. Never follow a link into another folder.
    private static func finish(_ old: URL, into new: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: old.path)) ?? [] {
            let one = old.appendingPathComponent(name, isDirectory: false), other = new.appendingPathComponent(name, isDirectory: false)
            if kind(one) == .typeDirectory, kind(other) == .typeDirectory {
                finish(one, into: other)
            } else {
                var a = stat(), b = stat()
                if name == ".DS_Store" || (lstat(one.path, &a) == 0 && lstat(other.path, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino) {
                    unlink(one.path)
                }
            }
        }
        rmdir(old.path)
    }
}
