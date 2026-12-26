import Foundation

/// Checks the parts of the updater that need no network and no signed app: versions, and reading the feed. And what happens to the things that
/// were kept under the helper's former name.
@main struct UpdaterTests {
    static func main() {
        var failures = 0
        func expect(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAILED: \(message)") } }

        expect(Updater.numbers("v3.2.1") == [3, 2, 1] && Updater.numbers("3.10") == [3, 10] && Updater.numbers("v4.0.0-beta") == [4, 0, 0], "a version's numbers")
        expect(Updater.isNewer("3.2.1", than: "3.2.0") && Updater.isNewer("3.10.0", than: "3.9.9") && Updater.isNewer("4.0", than: "3.99.99") && Updater.isNewer("3.2.0.1", than: "3.2.0"), "newer is newer, number by number")
        expect(!Updater.isNewer("3.2.0", than: "3.2.0") && !Updater.isNewer("3.2", than: "3.2.0") && !Updater.isNewer("3.1.9", than: "3.2.0") && !Updater.isNewer("", than: "3.2.0"), "the same or older is not")

        func replaces(_ version: String, _ build: String?) -> Bool {
            Updater.supersedes("3.6.0", build: "29", former: version, build: build)
        }
        expect(replaces("3.5.2", "99") && replaces("3.6", "29") && replaces("3.6.0", "28.1"), "remove only superseded builds")
        expect(!replaces("3.6.0", "30") && !replaces("3.6", "29.1") && !replaces("3.7", "1"), "preserve a newer build under the former name")
        expect(!replaces("3.6.0", nil) && !replaces("3.6.0", "29beta") && !replaces("?", "3"), "an uncertain comparison never removes an app")

        func feed(tag: String = "v3.3.0", draft: Bool = false, pre: Bool = false, name: String = "FCP-Toolkit-3.3.0.zip",
                  url: String = "https://github.com/channelramble/FCP-TOOLKIT/releases/download/v3.3.0/FCP-Toolkit-3.3.0.zip", digest: String? = "sha256:abc123") -> Data {
            var asset: [String: Any] = ["name": name, "browser_download_url": url, "size": 5_000_000]
            if let digest { asset["digest"] = digest }
            let other: [String: Any] = ["name": "notes.txt", "browser_download_url": "https://example.com/notes.txt"]
            // What versions up to 3.5.2 look for. It comes first, as it does by the alphabet.
            let former: [String: Any] = ["name": "FCP-Audio-Master-3.3.0.zip", "browser_download_url": "https://example.com/FCP-Audio-Master-3.3.0.zip", "digest": "sha256:former"]
            return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": pre, "assets": [other, former, asset]])
        }
        let release = Updater.parse(feed())
        expect(release?.version == "3.3.0" && release?.archive.lastPathComponent == "FCP-Toolkit-3.3.0.zip" && release?.digest == "abc123", "a release is read from GitHub's answer: \(String(describing: release))")
        expect(Updater.parse(feed(draft: true)) == nil && Updater.parse(feed(pre: true)) == nil, "a draft or a pre-release is not an update")
        expect(Updater.parse(feed(name: "something-else.zip")) == nil && Updater.parse(feed(name: "FCP-Toolkit-3.3.0.dmg")) == nil, "only the release's own ZIP will do")
        expect(Updater.parse(feed(url: "http://example.com/FCP-Toolkit-3.3.0.zip")) == nil, "and only over https")
        expect(Updater.parse(feed(digest: nil))?.digest == nil && Updater.parse(feed(digest: "md5:1"))?.digest == nil, "a release without a SHA-256 has none")
        expect(Updater.parse(feed(url: "file:///tmp/FCP-Toolkit-3.3.0.zip")) == nil && Updater.parse(feed(url: "http://127.0.0.1:8000/FCP-Toolkit-3.3.0.zip")) == nil, "a file on this Mac is no archive for the real feed")
        expect(Updater.parse(feed(url: "file:///tmp/FCP-Toolkit-3.3.0.zip"), lenient: true)?.archive.isFileURL == true, "only for a feed set by hand")
        let plain = "Archive:  x.zip\nZip file size: 5 bytes, number of entries: 3\ndrwxr-xr-x  2.1 unx        0 bx stor 26-Dec-20 01:10 FCP Toolkit/\n-rwxr-xr-x  2.1 unx     4442 bX defN 26-Dec-20 00:55 FCP Toolkit/Install.command\n3 files, 4442 bytes uncompressed, 1000 bytes compressed:  77.5%\n"
        expect(Updater.safe(listing: plain), "an archive of files and folders may be unpacked")
        expect(!Updater.safe(listing: plain + "lrwxr-xr-x  2.1 unx       11 bx stor 26-Dec-20 01:10 FCP Toolkit/Helper\n"), "one with a link in it may not")
        expect(!Updater.safe(listing: plain.replacingOccurrences(of: "     4442 bX", with: " 900000000 bX")) && !Updater.safe(listing: ""), "nor one that unpacks to far more than a release, nor an empty one")
        expect(Updater.appName == "FCP Toolkit.app" && Updater.formerAppName == "FCP Audio Master.app" && Updater.identifier == "com.channelramble.sf-outline-captions.quotes",
               "the names the releases, the installer and macOS go by")
        expect(Updater.parse(Data("not json".utf8)) == nil && Updater.parse(Data("{}".utf8)) == nil && Updater.parse(feed(tag: "latest")) == nil, "nonsense is no release")
        // Where an update goes in: where the program runs from, unless that is macOS's hidden copy of a downloaded app. Then
        // the app is looked for in the Applications folders, and only the very build that is running counts.
        expect(Updater.installed == Bundle.main.bundleURL, "a program that runs from its own place is updated there")
        if let own = Bundle.main.executableURL {
            expect(Updater.isRunningBuild(own), "a program knows its own build on disk")
        }
        expect(!Updater.isRunningBuild(URL(fileURLWithPath: "/bin/ls")) && !Updater.isRunningBuild(URL(fileURLWithPath: "/nowhere/at/all.app")), "and takes no other for it")
        // Two accounts of one Mac can each have the same build: the copy this account may change is the one to update.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("updater-tests-\(getpid())"), files = FileManager.default
        let theirs = folder.appendingPathComponent("theirs/Helper.app"), mine = folder.appendingPathComponent("mine/Helper.app")
        for app in [theirs, mine] { try? files.createDirectory(at: app, withIntermediateDirectories: true) }
        try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: theirs.deletingLastPathComponent().path)
        expect(!Updater.canReplace(theirs) && Updater.canReplace(mine), "an app in a folder that cannot be written to cannot be replaced")
        expect(Updater.choice(among: [theirs, mine]) == mine && Updater.choice(among: [theirs]) == theirs && Updater.choice(among: []) == nil, "the copy that can be replaced is the one, before one that cannot")
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: theirs.deletingLastPathComponent().path)
        try? files.removeItem(at: folder)
        let now = Date()
        expect(Updater.due(nil, now: now) && Updater.due(now - 86_401, now: now) && !Updater.due(now - 3600, now: now), "an update is looked for once a day")
        expect(Updater.due(now + 45 * 86_400, now: now), "and at once when the last look lies ahead, made while the clock was wrong")
        // This test program is no installed, signed helper, so it must refuse to update itself.
        expect(Updater.reason != nil, "a program that is not the installed app does not update: \(Updater.reason ?? "nil")")
        expect(Updater.apply() == nil, "and puts nothing in place")

        if let executable = Bundle.main.executableURL {
            // An executable copied into an isolated directory has the running build's code hash. No installed
            // app, live update settings, launch services, network or developer certificate is needed here.
            do {
                let directory = files.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString)", isDirectory: true)
                try files.createDirectory(at: directory, withIntermediateDirectories: true)
                defer {
                    try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
                    try? files.removeItem(at: directory)
                }
                let target = directory.appendingPathComponent("current"), waiting = directory.appendingPathComponent("waiting")
                let next = Data("next".utf8), other = Data("already replaced".utf8)
                try files.copyItem(at: executable, to: target)
                try next.write(to: waiting)
                let rejected = Updater.replace(target, with: waiting, version: "1.0") { $0 == target ? "bad second check" : nil }
                expect(rejected != nil && Updater.isRunningBuild(target), "a failed recheck swaps the running build back")
                try next.write(to: waiting)
                let stale = Updater.replace(target, with: waiting, version: "1.0") { _ in
                    try? other.write(to: target, options: .atomic)
                    return nil
                }
                expect(stale != nil && (try? Data(contentsOf: target)) == other, "a staged update never overwrites a newer manual install")
                try files.removeItem(at: target)
                try files.copyItem(at: executable, to: target)
                try next.write(to: waiting)
                var checks = 0
                let success = Updater.replace(target, with: waiting, version: "1.0") { file in
                    checks += 1
                    return (try? Data(contentsOf: file)) == next ? nil : "wrong file"
                }
                expect(success == nil && checks == 2 && (try? Data(contentsOf: target)) == next &&
                       (try? files.contentsOfDirectory(atPath: directory.path)) == ["current"], "only the checked build stays")
                try files.removeItem(at: target)
                try files.copyItem(at: executable, to: target)
                try next.write(to: waiting)
                let failed = Updater.replace(target, with: waiting, version: "1.0") { file in
                    guard file == target else { return nil }
                    try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
                    return "bad second check"
                }
                let left = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                expect(failed != nil && left.contains(where: Updater.isRunningBuild), "a rollback without permission leaves a working copy")
            } catch { expect(false, "replacing the helper: \(error)") }
        }

        failures += MoveTests.run()

        print(failures == 0 ? "All updater checks passed." : "\(failures) updater checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}

/// What was kept under the helper's former name goes by its new one (`Toolkit.moveIn`), in a library of its own for each case.
enum MoveTests {
    static let files = FileManager.default, room = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-toolkit-move-tests-\(getpid())", isDirectory: true)

    /// ~/Library as a case finds it: texts by their paths, and links by theirs.
    static func library(_ name: String, _ texts: [String: String], links: [String: String] = [:]) throws -> URL {
        let library = room.appendingPathComponent(name, isDirectory: true)
        for folder in ["Application Support", "Caches", "Logs"] { try files.createDirectory(at: library.appendingPathComponent(folder), withIntermediateDirectories: true) }
        for (path, text) in texts {
            let file = library.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        for (path, end) in links { try files.createSymbolicLink(atPath: library.appendingPathComponent(path).path, withDestinationPath: end) }
        return library
    }
    static func text(_ library: URL, _ path: String) -> String? { try? String(contentsOf: library.appendingPathComponent(path), encoding: .utf8) }
    static func link(_ library: URL, _ path: String) -> String? { try? files.destinationOfSymbolicLink(atPath: library.appendingPathComponent(path).path) }
    static func names(_ library: URL, _ folder: String) -> [String] { ((try? files.contentsOfDirectory(atPath: library.appendingPathComponent(folder).path)) ?? []).sorted() }

    static func run() -> Int {
        var failures = 0
        func expect(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAILED: \(message)") } }
        defer { try? files.removeItem(at: room) }
        let old = "Application Support/FCP Audio Master", new = "Application Support/FCP Toolkit"
        do {
            // As it is on a Mac with 3.5: everything goes along, in one step, and an older version or a project finds it by the former name as well.
            let kept = ["\(old)/models/ggml.bin": "model", "\(old)/undo A 1.json": "undo", "\(old)/reviews/tech-1/cut.json": "picks", "\(old)/edit-tech.md": "Never cut the price.", "\(old)/Bleep.wav": "tone",
                        "Caches/FCP Audio Master/heard/a.json": "heard", "Logs/FCP Audio Master.log": "caption\n"]
            let library = try library("usual", kept)
            expect(Toolkit.place(.support, in: library).lastPathComponent == "FCP Audio Master" && Toolkit.place(.caches, in: library).lastPathComponent == "FCP Audio Master"
                   && Toolkit.place(.log, in: library).lastPathComponent == "FCP Audio Master.log", "until it has moved everything is used where it is")
            for time in 1...2 {
                Toolkit.moveIn(in: library)
                expect(kept.allSatisfy { text(library, $0.key.replacingOccurrences(of: "FCP Audio Master", with: "FCP Toolkit")) == $0.value }, "everything goes by its new name, move \(time)")
                expect(names(library, "Application Support") == ["FCP Audio Master", "FCP Toolkit"] && link(library, old) == "FCP Toolkit", "a link stays behind, move \(time): \(names(library, "Application Support"))")
                expect(names(library, "Caches") == ["FCP Toolkit"] && names(library, "Logs") == ["FCP Toolkit.log"], "and nothing else, move \(time)")
                expect(names(library, new) == ["Bleep.wav", "edit-tech.md", "models", "reviews", "undo A 1.json"], "nothing is put inside itself, move \(time): \(names(library, new))")
            }
            expect(Toolkit.place(.support, in: library).lastPathComponent == "FCP Toolkit" && Toolkit.place(.log, in: library).lastPathComponent == "FCP Toolkit.log", "from then on the new places are used")
            // An older version at work again: it makes sure of its folder, and writes and reads there.
            let former = library.appendingPathComponent(old, isDirectory: true)
            try files.createDirectory(at: former, withIntermediateDirectories: true)
            try Data("later".utf8).write(to: former.appendingPathComponent("undo B 2.json"), options: .atomic)
            expect(text(library, "\(new)/undo B 2.json") == "later" && text(library, "\(old)/models/ggml.bin") == "model", "an older version works in the same folder")
            Toolkit.moveIn(in: library)
            expect(link(library, old) == "FCP Toolkit" && text(library, "\(new)/undo B 2.json") == "later", "and changes nothing about that")
            // The folder is thrown away and the link is not. What is written next makes the folder again, and the link leads there.
            try files.removeItem(at: library.appendingPathComponent(new))
            expect(Toolkit.place(.support, in: library).lastPathComponent == "FCP Toolkit", "a link that leads nowhere is no folder")
            Toolkit.moveIn(in: library)
            expect(names(library, "Application Support") == ["FCP Audio Master"], "nor is it moved")
        } catch { expect(false, "the usual move: \(error)") }
        do {
            let library = try library("new", [:])
            Toolkit.moveIn(in: library)
            expect(["Application Support", "Caches", "Logs"].allSatisfy { names(library, $0).isEmpty } && Toolkit.place(.support, in: library).lastPathComponent == "FCP Toolkit", "on a new Mac there is nothing to move, and nothing is made")
        } catch { expect(false, "a new Mac: \(error)") }
        do {
            // Both are there. What only the old one has goes over, nothing is written over, and the rest of the old one is kept inside the new
            // one. The former name leads to the new one, or a finished project would have no tone and an older version a folder of its own.
            let library = try library("both", ["\(old)/undo A 1.json": "old", "\(old)/undo B 2.json": "only old", "\(old)/reviews/one/cut.json": "one", "\(old)/reviews/two/cut.json": "two", "\(old)/.DS_Store": "x",
                                               "\(old)/update/ready/9.9/a": "waiting",
                                               "\(new)/undo A 1.json": "new", "\(new)/reviews/two/cut.json": "new two", "\(new)/.DS_Store": "y",
                                               "Caches/FCP Audio Master/heard/a.json": "a", "Caches/FCP Toolkit/heard/b.json": "b", "Logs/FCP Audio Master.log": "old", "Logs/FCP Toolkit.log": "new"])
            expect(Toolkit.place(.support, in: library).lastPathComponent == "FCP Audio Master", "as long as something of its own is there, the former name is the place")
            for time in 1...2 {
                Toolkit.moveIn(in: library)
                expect(text(library, "\(new)/undo A 1.json") == "new" && text(library, "\(new)/reviews/two/cut.json") == "new two" && text(library, "Logs/FCP Toolkit.log") == "new", "nothing is written over, move \(time)")
                expect(text(library, "\(new)/undo B 2.json") == "only old" && text(library, "\(new)/reviews/one/cut.json") == "one", "what only the old folder has goes over, move \(time)")
                let rest = names(library, new).filter { $0.hasPrefix("FCP Audio Master ") }
                expect(rest.count == 1 && text(library, "\(new)/\(rest.first ?? "")/undo A 1.json") == "old" && text(library, "\(new)/\(rest.first ?? "")/reviews/two/cut.json") == "two", "what both have is kept inside, move \(time): \(names(library, new))")
                expect(link(library, old) == "FCP Toolkit" && names(library, "Application Support") == ["FCP Audio Master", "FCP Toolkit"], "the former name leads to the new folder, move \(time)")
                expect(!files.fileExists(atPath: library.appendingPathComponent("\(new)/update").path), "an update the old one had waiting is not taken along, move \(time)")
            }
            expect(names(library, "Caches") == ["FCP Toolkit"] && names(library, "Logs") == ["FCP Toolkit.log"], "what was heard and the log are not kept twice")
            // Without anything in both, the old folder goes and the link takes its place.
            let clean = try MoveTests.library("apart", ["\(old)/undo B 2.json": "old", "\(old)/models/m.bin": "m", "\(new)/undo A 1.json": "new", "\(new)/models/n.bin": "n"])
            Toolkit.moveIn(in: clean)
            expect(link(clean, old) == "FCP Toolkit" && names(clean, new) == ["models", "undo A 1.json", "undo B 2.json"] && names(clean, "\(new)/models") == ["m.bin", "n.bin"], "two folders with nothing in common become one")
        } catch { expect(false, "both folders: \(error)") }
        do {
            // The editor keeps the folder on another drive, through a link of their own.
            let library = try library("elsewhere", ["drive/things/undo A 1.json": "undo"], links: [old: "../drive/things"])
            Toolkit.moveIn(in: library)
            expect(link(library, new) == "../drive/things" && link(library, old) == "FCP Toolkit" && text(library, "\(new)/undo A 1.json") == "undo" && text(library, "\(old)/undo A 1.json") == "undo", "a folder that is kept elsewhere stays there")
            Toolkit.moveIn(in: library)
            expect(link(library, new) == "../drive/things" && link(library, old) == "FCP Toolkit", "also the next time")
            // The same with a folder of today's name beside it: nothing that is on the drive is moved off it.
            let two = try MoveTests.library("elsewhere-two", ["drive/things/undo A 1.json": "undo", "\(new)/undo B 2.json": "new"], links: [old: "../drive/things"])
            Toolkit.moveIn(in: two)
            expect(text(two, "drive/things/undo A 1.json") == "undo" && text(two, "\(new)/undo B 2.json") == "new" && link(two, old) == "../drive/things", "a folder elsewhere is never emptied")
            expect(Toolkit.place(.support, in: two).lastPathComponent == "FCP Audio Master", "and it is the one that is used")
            // And where the editor has put the link under today's name.
            let own = try MoveTests.library("elsewhere-new", ["drive/things/undo A 1.json": "undo", "\(old)/undo B 2.json": "old"], links: [new: "../drive/things"])
            Toolkit.moveIn(in: own)
            expect(text(own, "drive/things/undo A 1.json") == "undo" && text(own, "\(old)/undo B 2.json") == "old" && link(own, new) == "../drive/things", "the editor's own link under today's name stays as it is")
        } catch { expect(false, "a folder elsewhere: \(error)") }
        do {
            // The former name leads nowhere: the drive the folder is on is not there. Nothing is made in its place.
            let library = try library("away", [:], links: [old: "/Volumes/not there/things"])
            Toolkit.moveIn(in: library)
            expect(link(library, new) == "/Volumes/not there/things" && link(library, old) == "FCP Toolkit", "a link to a drive that is away is carried over as it is: \(names(library, "Application Support"))")
            // Cut off by a version that made its link last: the folder has today's name and the former one is not there.
            let half = try MoveTests.library("half", ["\(new)/Bleep.wav": "tone"])
            Toolkit.moveIn(in: half)
            expect(Toolkit.place(.support, in: half).lastPathComponent == "FCP Toolkit" && text(half, "\(new)/Bleep.wav") == "tone", "only the new folder is there: it is used")
        } catch { expect(false, "links: \(error)") }
        do {
            // Several copies start at the same moment. One moves, and none undoes what another has done.
            for round in 1...40 {
                let library = try library("race-\(round)", ["\(old)/undo A 1.json": "undo", "\(old)/models/m.bin": "m", "\(new)/undo B 2.json": "new"].filter { round % 2 == 0 || !$0.key.hasPrefix(new) })
                DispatchQueue.concurrentPerform(iterations: 6) { _ in Toolkit.moveIn(in: library) }
                expect(link(library, old) == "FCP Toolkit" && text(library, "\(new)/undo A 1.json") == "undo" && text(library, "\(old)/models/m.bin") == "m", "several at once, round \(round): \(names(library, "Application Support")) \(names(library, new))")
            }
        } catch { expect(false, "several at once: \(error)") }
        do {
            let library = try library("first", ["Application Support/SF Outline Captions/last-audio-balance.json": "undo"])
            Toolkit.moveIn(in: library)
            expect(names(library, "Application Support") == ["FCP Toolkit"] && text(library, "\(new)/last-audio-balance.json") == "undo", "a folder from before 2.2 comes along")
        } catch { expect(false, "a folder from before 2.2: \(error)") }
        do {
            // It may not be renamed. Then it is used as it is, and nothing is lost.
            let library = try library("shut", ["\(old)/undo A 1.json": "undo", "Logs/FCP Audio Master.log": "caption\n"]), support = library.appendingPathComponent("Application Support")
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: support.path)
            Toolkit.moveIn(in: library)
            expect(Toolkit.place(.support, in: library).lastPathComponent == "FCP Audio Master" && text(library, "\(old)/undo A 1.json") == "undo", "a folder that cannot be renamed is used as it is")
            expect(names(library, "Logs") == ["FCP Toolkit.log"], "and the others go by their new names all the same")
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: support.path)
            Toolkit.moveIn(in: library)
            expect(link(library, old) == "FCP Toolkit" && text(library, "\(new)/undo A 1.json") == "undo", "as soon as it can be, it is")
        } catch { expect(false, "a folder that cannot be renamed: \(error)") }
        do {
            // The installer may already have put a model under today's name by the time the very first command runs.
            let first = "Application Support/SF Outline Captions"
            let library = try library("first-after-model", ["\(first)/last-audio-balance.json": "undo", "\(new)/models/speech.bin": "model"])
            Toolkit.moveIn(in: library)
            expect(text(library, "\(new)/last-audio-balance.json") == "undo" && text(library, "\(new)/models/speech.bin") == "model",
                   "a model installed before the first command does not hide the pre-2.2 undo record")
            let different = try MoveTests.library("different-tones", ["\(old)/Bleep.wav": "first tone", "\(new)/Bleep.wav": "second tone"])
            Toolkit.moveIn(in: different)
            expect(text(different, "\(old)/Bleep.wav") == "first tone" && text(different, "\(new)/Bleep.wav") == "second tone",
                   "two projects that use different tones keep playing their own")
            // Merging the folders changes which file a relative tone link plays, even when the two links
            // contain identical text. Keep both projects playing their original sound.
            for hasSecondLink in [false, true] {
                var links = ["\(old)/Bleep.wav": "file.wav"]
                if hasSecondLink { links["\(new)/Bleep.wav"] = "file.wav" }
                let tones = try MoveTests.library("tone-link-\(hasSecondLink)", ["\(old)/file.wav": "first", "\(new)/file.wav": "other"], links: links)
                Toolkit.moveIn(in: tones)
                expect(text(tones, "\(old)/Bleep.wav") == "first" && text(tones, "\(new)/Bleep.wav") == (hasSecondLink ? "other" : nil),
                       "relative links still play their own tone, second link: \(hasSecondLink)")
            }
            let model = "models/speech.bin"
            let distinct = try MoveTests.library("different-models", ["\(old)/\(model)": "verified", "\(new)/\(model)": "wrong"])
            let redirect = try MoveTests.library("linked-models", ["\(old)/\(model)": "verified", "\(new)/models/other": "different"],
                                                 links: ["\(new)/\(model)": "../../FCP Audio Master/\(model)"])
            let directory = try MoveTests.library("linked-folder", ["\(old)/\(model)": "verified", "\(new)/file": "item"],
                                                  links: ["\(new)/models": "../FCP Audio Master/models"])
            for example in [distinct, redirect, directory] {
                for _ in 0..<2 { Toolkit.moveIn(in: example) }
                expect(Toolkit.place(.support, in: example).lastPathComponent == Toolkit.formerName &&
                       text(example, "\(old)/\(model)") == "verified" && text(example, "\(new)/\(model)") == (example == distinct ? "wrong" : "verified"),
                       "neither hide a verified model nor make a link cycle in \(example.lastPathComponent)")
            }
            let shared = try MoveTests.library("shared-model", ["\(old)/\(model)": "verified", "\(new)/models/other": "different"])
            try files.linkItem(at: shared.appendingPathComponent("\(old)/\(model)"), to: shared.appendingPathComponent("\(new)/\(model)"))
            Toolkit.moveIn(in: shared)
            expect(link(shared, old) == Toolkit.name && text(shared, "\(new)/\(model)") == "verified", "a model already shared by the installer can move")
            // A read-only folder may hold some of the files already. A failed merge must not hide another file.
            let blocked = try MoveTests.library("blocked", ["\(old)/Bleep.wav": "tone", "\(old)/reviews/upload/cut.json": "picks", "\(new)/reviews/a.txt": "mine"])
            let subfolder = blocked.appendingPathComponent("\(new)/reviews")
            try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: subfolder.path)
            defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: subfolder.path) }
            Toolkit.moveIn(in: blocked)
            expect(text(blocked, "\(old)/Bleep.wav") == "tone" && text(blocked, "\(old)/reviews/upload/cut.json") == "picks" &&
                   Toolkit.place(.support, in: blocked).lastPathComponent == "FCP Audio Master", "a blocked move keeps all original paths usable")
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: subfolder.path)
            Toolkit.moveIn(in: blocked)
            expect(link(blocked, old) == "FCP Toolkit" && text(blocked, "\(new)/reviews/upload/cut.json") == "picks" &&
                   text(blocked, "\(old)/Bleep.wav") == "tone", "a blocked merge resumes when it is allowed")
            // An interrupted merge already linked a large file, but has not changed the folder names yet.
            let half = try MoveTests.library("interrupted-merge", ["\(old)/Bleep.wav": "tone", "\(old)/undo.json": "undo", "\(new)/edit.txt": "rules"])
            try files.linkItem(at: half.appendingPathComponent("\(old)/Bleep.wav"), to: half.appendingPathComponent("\(new)/Bleep.wav"))
            Toolkit.moveIn(in: half)
            expect(link(half, old) == "FCP Toolkit" && text(half, "\(old)/Bleep.wav") == "tone" && text(half, "\(new)/undo.json") == "undo" &&
                   names(half, new) == ["Bleep.wav", "edit.txt", "undo.json"], "an interrupted merge does not leave a duplicate tree")
        } catch { expect(false, "a partial move: \(error)") }
        do {
            // An unrelated file with the old folder name or a folder where the old log would be cannot
            // belong to the helper. Leave both in place, even if the new locations are already populated.
            let stray = try library("stray", [old: "mine", "Caches/FCP Audio Master": "mine", "Caches/FCP Toolkit/cache": "test",
                                              "Logs/FCP Audio Master.log/notes": "mine", "Logs/FCP Toolkit.log": "log"])
            Toolkit.moveIn(in: stray)
            expect(text(stray, old) == "mine" && text(stray, "Caches/FCP Audio Master") == "mine" &&
                   text(stray, "Logs/FCP Audio Master.log/notes") == "mine", "unrelated files and folders are never removed or renamed")
            expect(Toolkit.place(.support, in: stray).lastPathComponent == "FCP Toolkit" &&
                   Toolkit.place(.caches, in: stray).lastPathComponent == "FCP Toolkit" &&
                   Toolkit.place(.log, in: stray).lastPathComponent == "FCP Toolkit.log", "a wrong-type item does not block the helper")
            let linked = try library("user-link", ["\(new)/models/base.bin": "model", "drive/item": "outside", "\(old)/reviews/one": "data"],
                                     links: ["\(old)/saved": "../../drive/item"])
            Toolkit.moveIn(in: linked)
            expect(link(linked, "\(new)/saved") == "../../drive/item" && text(linked, "\(old)/saved") == "outside" &&
                   text(linked, "drive/item") == "outside", "a merged user link still points to the same external file")
            let staged = try library("link-before-swap", ["\(old)/Bleep.wav": "tone"], links: [new: "FCP Toolkit"])
            Toolkit.moveIn(in: staged)
            expect(text(staged, "\(old)/Bleep.wav") == "tone" && link(staged, old) == "FCP Toolkit" &&
                   text(staged, "\(new)/Bleep.wav") == "tone", "a temporary link left just before the swap is reusable")
        } catch { expect(false, "existing names: \(error)") }
        return failures
    }
}
