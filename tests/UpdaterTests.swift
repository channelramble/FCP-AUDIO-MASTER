import Foundation

/// Checks the parts of the updater that need no network and no signed app: versions, and reading the feed.
@main struct UpdaterTests {
    static func main() {
        var failures = 0
        func expect(_ condition: Bool, _ message: String) { if !condition { failures += 1; print("FAILED: \(message)") } }

        expect(Updater.numbers("v3.2.1") == [3, 2, 1] && Updater.numbers("3.10") == [3, 10] && Updater.numbers("v4.0.0-beta") == [4, 0, 0], "a version's numbers")
        expect(Updater.isNewer("3.2.1", than: "3.2.0") && Updater.isNewer("3.10.0", than: "3.9.9") && Updater.isNewer("4.0", than: "3.99.99") && Updater.isNewer("3.2.0.1", than: "3.2.0"), "newer is newer, number by number")
        expect(!Updater.isNewer("3.2.0", than: "3.2.0") && !Updater.isNewer("3.2", than: "3.2.0") && !Updater.isNewer("3.1.9", than: "3.2.0") && !Updater.isNewer("", than: "3.2.0"), "the same or older is not")

        func feed(tag: String = "v3.3.0", draft: Bool = false, pre: Bool = false, name: String = "FCP-Audio-Master-3.3.0.zip",
                  url: String = "https://github.com/channelramble/FCP-AUDIO-MASTER/releases/download/v3.3.0/FCP-Audio-Master-3.3.0.zip", digest: String? = "sha256:abc123") -> Data {
            var asset: [String: Any] = ["name": name, "browser_download_url": url, "size": 5_000_000]
            if let digest { asset["digest"] = digest }
            let other: [String: Any] = ["name": "notes.txt", "browser_download_url": "https://example.com/notes.txt"]
            return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft, "prerelease": pre, "assets": [other, asset]])
        }
        let release = Updater.parse(feed())
        expect(release?.version == "3.3.0" && release?.archive.lastPathComponent == "FCP-Audio-Master-3.3.0.zip" && release?.digest == "abc123", "a release is read from GitHub's answer: \(String(describing: release))")
        expect(Updater.parse(feed(draft: true)) == nil && Updater.parse(feed(pre: true)) == nil, "a draft or a pre-release is not an update")
        expect(Updater.parse(feed(name: "something-else.zip")) == nil && Updater.parse(feed(name: "FCP-Audio-Master-3.3.0.dmg")) == nil, "only the release's own ZIP will do")
        expect(Updater.parse(feed(url: "http://example.com/FCP-Audio-Master-3.3.0.zip")) == nil, "and only over https")
        expect(Updater.parse(feed(digest: nil))?.digest == nil && Updater.parse(feed(digest: "md5:1"))?.digest == nil, "a release without a SHA-256 has none")
        expect(Updater.parse(feed(url: "file:///tmp/FCP-Audio-Master-3.3.0.zip")) == nil && Updater.parse(feed(url: "http://127.0.0.1:8000/FCP-Audio-Master-3.3.0.zip")) == nil, "a file on this Mac is no archive for the real feed")
        expect(Updater.parse(feed(url: "file:///tmp/FCP-Audio-Master-3.3.0.zip"), lenient: true)?.archive.isFileURL == true, "only for a feed set by hand")
        let plain = "Archive:  x.zip\nZip file size: 5 bytes, number of entries: 3\ndrwxr-xr-x  2.1 unx        0 bx stor 26-Dec-20 01:10 FCP Audio Master/\n-rwxr-xr-x  2.1 unx     4442 bX defN 26-Dec-20 00:55 FCP Audio Master/Install.command\n3 files, 4442 bytes uncompressed, 1000 bytes compressed:  77.5%\n"
        expect(Updater.safe(listing: plain), "an archive of files and folders may be unpacked")
        expect(!Updater.safe(listing: plain + "lrwxr-xr-x  2.1 unx       11 bx stor 26-Dec-20 01:10 FCP Audio Master/Helper\n"), "one with a link in it may not")
        expect(!Updater.safe(listing: plain.replacingOccurrences(of: "     4442 bX", with: " 900000000 bX")) && !Updater.safe(listing: ""), "nor one that unpacks to far more than a release, nor an empty one")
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

        print(failures == 0 ? "All updater checks passed." : "\(failures) updater checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
