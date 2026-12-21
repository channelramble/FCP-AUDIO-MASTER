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
        expect(Updater.parse(Data("not json".utf8)) == nil && Updater.parse(Data("{}".utf8)) == nil && Updater.parse(feed(tag: "latest")) == nil, "nonsense is no release")
        // This test program is no installed, signed helper, so it must refuse to update itself.
        expect(Updater.reason != nil, "a program that is not the installed app does not update: \(Updater.reason ?? "nil")")
        expect(Updater.apply() == nil, "and puts nothing in place")

        print(failures == 0 ? "All updater checks passed." : "\(failures) updater checks failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
