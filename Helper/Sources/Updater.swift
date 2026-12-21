import Foundation
import Security

/// Keeps the helper up to date from its releases on GitHub. The user asked for it on 2026-12-20: "build in an auto
/// updater for the helper app so it's easy to stay up to date with all the fixes."
///
/// Once a day, after a command, the helper asks GitHub for the latest release. A newer one is fetched and made ready
/// in the background (`stage`), and put in place at a moment the helper would be quitting anyway (`apply`): fifteen
/// minutes after the last command, or when Final Cut quits. So an update never interrupts a caption, and the next
/// command simply starts the new version.
///
/// What is fetched is only ever used if it is signed by the same developer as the helper that is running: its code
/// signature must satisfy the running helper's own designated requirement, nested programs included. Nothing from
/// the download is run before that check, and no script from it is run at all. A build that is signed ad hoc, as one
/// made without a certificate is, can therefore never be updated or be an update. The request to GitHub carries
/// nothing about the user or their Mac.
enum Updater {
    static let feed = "https://api.github.com/repos/channelramble/FCP-AUDIO-MASTER/releases/latest"
    static let identifier = "com.channelramble.sf-outline-captions.quotes"
    static let appName = "FCP Audio Master.app"

    struct Release: Equatable {
        var version: String
        var archive: URL
        /// The archive's SHA-256, when the feed gives one.
        var digest: String?
    }

    enum Outcome: Equatable {
        /// Updates are not looked for here, and why.
        case off(String)
        case upToDate(String)
        /// A newer version is fetched, checked and waiting to be put in place.
        case staged(String)
        case failed(String)
    }

    // MARK: Versions and the feed

    /// The numbers of a version: "v3.2.1" is [3, 2, 1].
    static func numbers(_ version: String) -> [Int] {
        version.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    static func isNewer(_ version: String, than other: String) -> Bool {
        let a = numbers(version), b = numbers(other)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The release a feed describes: GitHub's answer for a repository's latest release. Drafts and pre-releases are
    /// not updates. The archive is the release's ZIP, and nothing else will do.
    static func parse(_ json: Data) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tag = object["tag_name"] as? String, tag.range(of: #"^[vV]?\d+(\.\d+)+$"#, options: .regularExpression) != nil,
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let assets = object["assets"] as? [[String: Any]] else { return nil }
        for asset in assets {
            guard let name = asset["name"] as? String, name.hasPrefix("FCP-Audio-Master-"), name.hasSuffix(".zip"),
                  let address = asset["browser_download_url"] as? String, let url = URL(string: address),
                  url.scheme == "https" || url.isFileURL || url.host == "127.0.0.1" else { continue }
            var digest = asset["digest"] as? String
            if let found = digest, found.hasPrefix("sha256:") { digest = String(found.dropFirst(7)) } else { digest = nil }
            return Release(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")), archive: url, digest: digest)
        }
        return nil
    }

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Why this copy of the helper does not update itself. Nil when it does.
    static var reason: String? {
        if UserDefaults.standard.object(forKey: "autoUpdate") != nil, !UserDefaults.standard.bool(forKey: "autoUpdate") { return "switched off (the autoUpdate setting)" }
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app", Bundle.main.bundleIdentifier == identifier else { return "not running from the installed app" }
        // A test copy carries no Services commands. Putting the release in its place would list every command twice.
        guard Bundle.main.object(forInfoDictionaryKey: "NSServices") != nil else { return "this is a test copy" }
        guard requirement() != nil else { return "this build is not signed by a developer certificate" }
        guard FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path), FileManager.default.isWritableFile(atPath: bundle.path) else {
            return "the app's folder cannot be written to"
        }
        return nil
    }

    /// One line for `--check`.
    static var state: String {
        if let reason { return "Updates: off, \(reason)." }
        if let waiting = staged() { return "Updates: automatic. \(waiting.version) is fetched and goes in when the helper next quits." }
        return "Updates: automatic."
    }

    // MARK: Signature

    /// What code must satisfy to count as this helper's own: the running helper's designated requirement, which names
    /// its identifier and the certificate it was signed with. Nil for an ad hoc signature, which names only one build.
    static func requirement() -> SecRequirement? {
        var code: SecCode?, fixed: SecStaticCode?, wanted: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
              SecCodeCopyDesignatedRequirement(fixed, [], &wanted) == errSecSuccess, let wanted else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(wanted, [], &text) == errSecSuccess, let text = text as String?,
              text.contains("certificate leaf"), !text.contains("cdhash") else { return nil }
        return wanted
    }

    /// Whether an app on disk is whole, and signed as this helper is.
    static func signedLikeThis(_ app: URL) -> Bool {
        guard let wanted = requirement() else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, wanted) == errSecSuccess
    }

    /// What is wrong with an app as an update to a version. Nil when it can be used.
    static func fault(in app: URL, version: String) -> String? {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] else { return "it is not an app" }
        guard info["CFBundleIdentifier"] as? String == identifier else { return "it is another app" }
        guard info["CFBundleShortVersionString"] as? String == version else { return "it is not version \(version)" }
        guard isNewer(version, than: current) else { return "it is not newer than \(current)" }
        guard signedLikeThis(app) else { return "it is not signed as this helper is" }
        return nil
    }

    // MARK: Where things are kept

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FCP Audio Master/update", isDirectory: true)
    }

    /// The update that is fetched and waiting, if there is one.
    static func staged() -> (version: String, app: URL)? {
        let ready = folder.appendingPathComponent("ready", isDirectory: true)
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: ready.path) else { return nil }
        for version in versions.sorted(by: { isNewer($0, than: $1) }) {
            let app = ready.appendingPathComponent(version, isDirectory: true).appendingPathComponent(appName)
            if FileManager.default.fileExists(atPath: app.path), isNewer(version, than: current) { return (version, app) }
        }
        return nil
    }

    private static func clear() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Fetching

    private static let lock = NSLock()
    nonisolated(unsafe) private static var busy = false
    nonisolated(unsafe) private static var looked = false

    /// Looks for an update in the background when it is time to: once a day, and once per launch at most.
    static func lookSoon() {
        guard reason == nil else { return }
        lock.lock()
        let already = looked
        looked = true
        lock.unlock()
        guard !already else { return }
        if let last = UserDefaults.standard.object(forKey: "updateChecked") as? Date, Date().timeIntervalSince(last) < 86_400, staged() == nil { return }
        Task.detached(priority: .utility) {
            let outcome = await stage()
            CaptionLog.note("update: \(outcome)")
        }
    }

    private static func begin() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if busy { return false }
        busy = true
        return true
    }

    private static func end() {
        lock.lock(); defer { lock.unlock() }
        busy = false
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        configuration.httpAdditionalHeaders = ["User-Agent": "FCP-Audio-Master-Updater", "Accept": "application/vnd.github+json"]
        return URLSession(configuration: configuration)
    }()

    private static func run(_ tool: String, _ arguments: [String], seconds: Double) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (-1, "") }
        let limit = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: limit)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        limit.cancel()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    private static func sha256(of file: URL) -> String? {
        let result = run("/usr/bin/shasum", ["-a", "256", file.path], seconds: 60)
        return result.status == 0 ? result.output.split(separator: " ").first.map(String.init) : nil
    }

    /// Asks the feed, and when it names a newer version fetches it, checks it and leaves it ready to be put in place.
    static func stage() async -> Outcome {
        if let reason { return .off(reason) }
        guard begin() else { return .failed("an update is already being fetched") }
        defer { end() }

        let address = UserDefaults.standard.string(forKey: "updateFeed") ?? feed
        guard let url = URL(string: address) else { return .failed("the feed's address is not one") }
        guard let (json, _) = try? await session.data(from: url) else { return .failed("GitHub could not be reached") }
        guard let release = parse(json) else { return .failed("the feed names no release that can be used") }
        UserDefaults.standard.set(Date(), forKey: "updateChecked")
        guard isNewer(release.version, than: current) else { clear(); return .upToDate(current) }
        if let waiting = staged(), waiting.version == release.version, fault(in: waiting.app, version: waiting.version) == nil { return .staged(waiting.version) }

        clear()
        let work = folder.appendingPathComponent("work", isDirectory: true)
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) } catch { return .failed("no room to work in") }
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = work.appendingPathComponent("release.zip")
        guard let (fetched, _) = try? await session.download(from: release.archive), (try? FileManager.default.moveItem(at: fetched, to: archive)) != nil else {
            return .failed("version \(release.version) could not be fetched")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int) ?? 0
        guard size > 100_000, size < 300_000_000 else { return .failed("what was fetched is not a release") }
        if let digest = release.digest, sha256(of: archive) != digest { return .failed("what was fetched does not match the release's checksum") }
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path], seconds: 120).status == 0 else { return .failed("the release could not be unpacked") }
        // The app is where the release keeps it: <folder>/Helper/FCP Audio Master.app.
        let tops = (try? FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)) ?? []
        guard let app = tops.map({ $0.appendingPathComponent("Helper").appendingPathComponent(appName) }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return .failed("the release holds no helper app")
        }
        if let fault = fault(in: app, version: release.version) { return .failed("version \(release.version) was not used: \(fault)") }
        // Signed as this helper is: now it may be run. It must start and say which version it is.
        let said = run(app.appendingPathComponent("Contents/MacOS/FCPAudioMaster").path, ["--check"], seconds: 20)
        guard said.status == 0, said.output.contains("FCP Audio Master \(release.version).") else { return .failed("version \(release.version) did not start") }
        let home = folder.appendingPathComponent("ready", isDirectory: true).appendingPathComponent(release.version, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: app, to: home.appendingPathComponent(appName))
        } catch { return .failed("version \(release.version) could not be kept") }
        return .staged(release.version)
    }

    // MARK: Putting it in place

    /// Puts the waiting update where the running helper is, and returns its version. Nil when there is none, or it
    /// could not be done, in which case the helper that was there is there still. Call it only when the helper has
    /// nothing running and is about to quit: the program on disk changes under it.
    static func apply() -> String? {
        guard reason == nil, let waiting = staged() else { return nil }
        guard fault(in: waiting.app, version: waiting.version) == nil else { clear(); return nil }
        let target = Bundle.main.bundleURL
        // Out of the way under a name that is no app, so that it is never listed beside the new one.
        let aside = folder.appendingPathComponent("previous-\(current).bundle")
        try? FileManager.default.removeItem(at: aside)
        do {
            try FileManager.default.moveItem(at: target, to: aside)
        } catch {
            CaptionLog.note("update: the helper could not be moved aside: \(error.localizedDescription)")
            return nil
        }
        do {
            try FileManager.default.moveItem(at: waiting.app, to: target)
            guard signedLikeThis(target) else { throw CocoaError(.fileReadCorruptFile) }
        } catch {
            // Back as it was.
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.moveItem(at: aside, to: target)
            CaptionLog.note("update: version \(waiting.version) did not go in, the helper is as it was: \(error.localizedDescription)")
            clear()
            return nil
        }
        // Final Cut's Services menu is told about the new one.
        let register = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = run(register, ["-f", target.path], seconds: 20)
        _ = run("/System/Library/CoreServices/pbs", ["-update"], seconds: 20)
        clear()
        UserDefaults.standard.set(waiting.version, forKey: "updatedTo")
        CaptionLog.note("update: now version \(waiting.version), was \(current)")
        return waiting.version
    }
}
