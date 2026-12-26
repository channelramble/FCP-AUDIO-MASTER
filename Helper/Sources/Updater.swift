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
///
/// Until 3.5.2 the helper was called FCP Audio Master, and what is installed looks for an update by that name: in the archive, the app and
/// the program. So every release has a second archive with the same app under the former name (Tools/make-release.zsh). An app that came that
/// way stands under the former name in Applications, and gives itself its new one when it quits (`settle`).
enum Updater {
    static let feed = "https://api.github.com/repos/channelramble/FCP-TOOLKIT/releases/latest"
    static let identifier = Toolkit.identifier
    static let appName = "\(Toolkit.name).app", formerAppName = "\(Toolkit.formerName).app"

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

    /// Match the installer's ordering when clearing a leftover app under the former name.
    /// A reissued build may have the same marketing version. Preserve it if the order is unknown.
    static func supersedes(_ version: String, build: String?, former: String, build old: String?) -> Bool {
        func valid(_ value: String) -> Bool {
            value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { $0.allSatisfy(\.isNumber) && Int($0) != nil }
        }
        guard valid(version), valid(former) else { return false }
        if isNewer(version, than: former) { return true }
        guard !isNewer(former, than: version), let build, let old, valid(build), valid(old) else { return false }
        return !isNewer(old, than: build)
    }

    /// The release a feed describes: GitHub's answer for a repository's latest release. Drafts and pre-releases are
    /// not updates. The archive is the release's ZIP, over https, and nothing else will do. `lenient` also lets an archive
    /// be a file on this Mac: only for a feed that was set by hand for a test (`updateFeed`), never for GitHub's.
    static func parse(_ json: Data, lenient: Bool = false) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tag = object["tag_name"] as? String, tag.range(of: #"^[vV]?\d+(\.\d+)+$"#, options: .regularExpression) != nil,
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let assets = object["assets"] as? [[String: Any]] else { return nil }
        for asset in assets {
            guard let name = asset["name"] as? String, name.hasPrefix("FCP-Toolkit-"), name.hasSuffix(".zip"),
                  let address = asset["browser_download_url"] as? String, let url = URL(string: address),
                  url.scheme == "https" || (lenient && (url.isFileURL || url.host == "127.0.0.1")) else { continue }
            var digest = asset["digest"] as? String
            if let found = digest, found.hasPrefix("sha256:") { digest = String(found.dropFirst(7)) } else { digest = nil }
            return Release(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")), archive: url, digest: digest)
        }
        return nil
    }

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Where the installed app is, which is where an update goes in. Nil when it cannot be told.
    ///
    /// Usually that is where this program runs from. But an app that was downloaded is run by macOS from a hidden
    /// read-only copy of it, made for each launch and gone after ("App Translocation"), and that goes on after its
    /// owner has approved the app in Privacy & Security. Until 3.4.1 the updater looked no further than that copy, so
    /// on the Mac of everybody who had downloaded the helper it said the folder could not be written to and never
    /// updated anything. Then the app is looked for where the installer puts it, and only the very build that is
    /// running counts. What an update brings was fetched by the helper itself and carries no mark of a download, so
    /// from the first update on macOS runs the app from its place.
    static var installed: URL? {
        let running = Bundle.main.bundleURL
        guard running.path.contains("/AppTranslocation/") else { return running }
        return choice(among: FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
            .flatMap { [$0.appendingPathComponent(appName), $0.appendingPathComponent(formerAppName)] }.filter(isRunningBuild))
    }

    /// Two accounts of one Mac can each have installed the same build. The copy this account may change is its own.
    /// Until 3.4.2 the first one counted, which was the other account's, and updates were off.
    static func choice(among copies: [URL]) -> URL? { copies.first(where: canReplace) ?? copies.first }

    /// Whether this account may put another app in an app's place.
    static func canReplace(_ app: URL) -> Bool {
        FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) && FileManager.default.isWritableFile(atPath: app.path)
    }

    /// Whether an app on disk is the very build that is running: the same hash of its code.
    static func isRunningBuild(_ app: URL) -> Bool {
        func hash(_ code: SecStaticCode) -> Data? {
            var information: CFDictionary?
            guard SecCodeCopySigningInformation(code, [], &information) == errSecSuccess else { return nil }
            return (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
        }
        var code: SecCode?, own: SecStaticCode?, other: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &own) == errSecSuccess, let own,
              SecStaticCodeCreateWithPath(app as CFURL, [], &other) == errSecSuccess, let other,
              let mine = hash(own), let theirs = hash(other) else { return false }
        return mine == theirs
    }

    /// Why this copy of the helper does not update itself. Nil when it does.
    static var reason: String? {
        if UserDefaults.standard.object(forKey: "autoUpdate") != nil, !UserDefaults.standard.bool(forKey: "autoUpdate") { return "switched off (the autoUpdate setting)" }
        guard let bundle = installed else { return "the app is not in the Applications folder. Run Install.command" }
        guard bundle.pathExtension == "app", Bundle.main.bundleIdentifier == identifier else { return "not running from the installed app" }
        // A test copy carries no Services commands. Putting the release in its place would list every command twice.
        guard Bundle.main.object(forInfoDictionaryKey: "NSServices") != nil else { return "this is a test copy" }
        guard requirement() != nil else { return "this build is not signed by a developer certificate" }
        guard canReplace(bundle) else { return "the app's folder cannot be written to" }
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
    /// its identifier and the certificate it was signed with. Nil for an ad hoc signature, which names only one build,
    /// and nil when the running helper itself no longer checks out against its own signature.
    static func requirement() -> SecRequirement? {
        var code: SecCode?, fixed: SecStaticCode?, wanted: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
              SecCodeCopyDesignatedRequirement(fixed, [], &wanted) == errSecSuccess, let wanted,
              SecCodeCheckValidity(code, [], wanted) == errSecSuccess else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(wanted, [], &text) == errSecSuccess, let text = text as String?,
              text.contains("certificate leaf"), !text.contains("cdhash") else { return nil }
        return wanted
    }

    /// Whether an app on disk is whole, nested programs and resources included, and signed as the requirement says.
    static func signed(_ app: URL, as wanted: SecRequirement) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, wanted) == errSecSuccess
    }

    /// What is wrong with an app as an update to a version, over the version that is running. Nil when it can be used.
    static func fault(in app: URL, version: String, over installed: String = current, wanted: SecRequirement? = nil) -> String? {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] else { return "it is not an app" }
        guard info["CFBundleIdentifier"] as? String == identifier else { return "it is another app" }
        guard info["CFBundleShortVersionString"] as? String == version else { return "it is not version \(version)" }
        guard isNewer(version, than: installed) else { return "it is not newer than \(installed)" }
        guard let wanted = wanted ?? requirement(), signed(app, as: wanted) else { return "it is not signed as this helper is" }
        return nil
    }

    // MARK: Where things are kept

    static var folder: URL {
        Toolkit.support.appendingPathComponent("update", isDirectory: true)
    }

    /// The name an update waits under. Not ".app": an app lying about with the helper's identifier and Services
    /// commands could be found by the system and listed, or started, beside the real one.
    static let waitingName = "\(Toolkit.name).waiting"

    /// The update that is fetched and waiting, if there is one.
    static func staged() -> (version: String, app: URL)? {
        let ready = folder.appendingPathComponent("ready", isDirectory: true)
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: ready.path) else { return nil }
        for version in versions.sorted(by: { isNewer($0, than: $1) }) where version.range(of: #"^\d+(\.\d+)+$"#, options: .regularExpression) != nil {
            let app = ready.appendingPathComponent(version, isDirectory: true).appendingPathComponent(waitingName)
            if FileManager.default.fileExists(atPath: app.path), isNewer(version, than: current) { return (version, app) }
        }
        return nil
    }

    /// Throws away what was fetched: the waiting update and anything half done.
    private static func clear() {
        for name in ["ready", "work"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// One updater at a time, in this process and in any other copy of the helper: a lock on a file. Nil when another
    /// holds it. Close the descriptor to let go.
    private static func hold() -> Int32? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); return nil }
        return descriptor
    }

    // MARK: Fetching

    private static let lock = NSLock()
    nonisolated(unsafe) private static var looked = false

    /// Whether it is time to look again: a day after the last look. A last look that lies ahead was made while the Mac's
    /// clock was wrong. Until 3.4.2 no update was looked for until that date had come.
    static func due(_ last: Date?, now: Date = Date()) -> Bool {
        guard let last else { return true }
        return last > now || now.timeIntervalSince(last) >= 86_400
    }

    /// Looks for an update in the background when it is time to: once a day, and once per launch at most.
    static func lookSoon() {
        guard reason == nil else { return }
        lock.lock()
        let already = looked
        looked = true
        lock.unlock()
        guard !already else { return }
        guard due(UserDefaults.standard.object(forKey: "updateChecked") as? Date) || staged() != nil else { return }
        Task.detached(priority: .utility) {
            let outcome = await stage()
            CaptionLog.note("update: \(outcome)")
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        // Nothing of the user's: not even the languages their Mac is set to, which the system would add.
        configuration.httpAdditionalHeaders = ["User-Agent": "FCP-Toolkit-Updater", "Accept": "application/vnd.github+json", "Accept-Language": "en"]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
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
        // Asked to stop when its time is up, and made to two seconds later.
        let limit = DispatchWorkItem {
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        }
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

    /// What an archive holds, from its listing: nil when it holds a symbolic link, which no release does and which
    /// could lead unpacking out of its folder, or when it would unpack to more than a release ever is.
    static func safe(listing: String) -> Bool {
        var total = 0
        for line in listing.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let kind = fields.first?.first else { continue }
            if kind == "l" { return false }
            if (kind == "-" || kind == "d"), fields.count > 3, let size = Int(fields[3]) { total += size }
        }
        return total > 0 && total < 500_000_000
    }

    /// Asks the feed, and when it names a newer version fetches it, checks it and leaves it ready to be put in place.
    static func stage() async -> Outcome {
        if let reason { return .off(reason) }
        guard let held = hold() else { return .failed("an update is already being fetched") }
        defer { close(held) }

        let override = UserDefaults.standard.string(forKey: "updateFeed")
        guard let url = URL(string: override ?? feed) else { return .failed("the feed's address is not one") }
        guard let (json, _) = try? await session.data(from: url) else { return .failed("GitHub could not be reached") }
        guard json.count < 1_000_000, let release = parse(json, lenient: override != nil) else { return .failed("the feed names no release that can be used") }
        UserDefaults.standard.set(Date(), forKey: "updateChecked")
        guard isNewer(release.version, than: current) else { clear(); return .upToDate(current) }
        guard let wanted = requirement() else { return .off("this build is not signed by a developer certificate") }
        if let waiting = staged(), waiting.version == release.version, fault(in: waiting.app, version: waiting.version, wanted: wanted) == nil { return .staged(waiting.version) }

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
        // Looked at before it is unpacked: no links, and no more than a release is.
        let listing = run("/usr/bin/zipinfo", [archive.path], seconds: 30)
        guard listing.status == 0, safe(listing: listing.output) else { return .failed("what was fetched is not laid out as a release is") }
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path], seconds: 120).status == 0 else { return .failed("the release could not be unpacked") }
        // The app is where the release keeps it: <folder>/Helper/FCP Toolkit.app. And really there: not somewhere
        // else that a link points to.
        let tops = (try? FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)) ?? []
        guard let app = tops.map({ $0.appendingPathComponent("Helper").appendingPathComponent(appName) }).first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              app.resolvingSymlinksInPath().path.hasPrefix(unpacked.resolvingSymlinksInPath().path + "/") else {
            return .failed("the release holds no helper app")
        }
        if let fault = fault(in: app, version: release.version, wanted: wanted) { return .failed("version \(release.version) was not used: \(fault)") }
        // Signed as this helper is: now it may be run. It must start and say which version it is, or putting it in
        // place would leave a helper that does not work, with no way to update again.
        let said = run(app.appendingPathComponent("Contents/MacOS/FCPToolkit").path, ["--check"], seconds: 20)
        guard said.status == 0, said.output.contains("\(Toolkit.name) \(release.version).") else { return .failed("version \(release.version) did not start") }
        let home = folder.appendingPathComponent("ready", isDirectory: true).appendingPathComponent(release.version, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: app, to: home.appendingPathComponent(waitingName))
        } catch { return .failed("version \(release.version) could not be kept") }
        return .staged(release.version)
    }

    // MARK: Putting it in place

    /// Puts the waiting update where the running helper is, and returns its version. Nil when there is none, or it
    /// could not be done, in which case the helper that was there is there still. Call it only when the helper has
    /// nothing running and is about to quit: the program on disk changes under it.
    ///
    /// The update is first moved beside the installed app, into the same folder, and checked there in full. Then the
    /// two change places in one step that either happens or does not (`renamex_np`, `RENAME_SWAP`), so there is no
    /// moment with no app in place. What is then in the app's place is checked once more, against the requirement
    /// taken from the running helper before anything moved, and the two are changed back if it fails.
    static func apply() -> String? {
        guard reason == nil, let waiting = staged() else { return nil }
        guard let held = hold() else { return nil }
        defer { close(held) }
        let was = current
        guard let wanted = requirement() else { return nil }
        guard let target = installed else { return nil }
        if let error = replace(target, with: waiting.app, version: waiting.version, checking: {
            fault(in: $0, version: waiting.version, over: was, wanted: wanted)
        }) {
            CaptionLog.note("update: \(error)")
            clear()
            return nil
        }
        clear()
        UserDefaults.standard.set(waiting.version, forKey: "updatedTo")
        CaptionLog.note("update: now version \(waiting.version), was \(was)")
        // Final Cut's Services menu is told about the new one. Not on the caller's thread: it can take a while.
        DispatchQueue.global(qos: .utility).async { tell(of: target, seconds: 20) }
        return waiting.version
    }

    /// Install a staged copy only over this running build. The installer or another account may already have
    /// replaced it since this helper last checked. The same validation runs both before and after the swap.
    static func replace(_ target: URL, with waiting: URL, version: String, checking fault: (URL) -> String?) -> String? {
        let files = FileManager.default, folder = target.deletingLastPathComponent()
        let beside = folder.appendingPathComponent(".\(Toolkit.name).update-\(version)-\(UUID().uuidString)")
        do { try files.moveItem(at: waiting, to: beside) } catch {
            return "version \(version) could not be brought beside the helper: \(error.localizedDescription)"
        }
        // Keep the folders open across validation. A manual install can replace either path while
        // a signature or version is being checked. Never roll back over that other installation.
        func stillThere(_ descriptor: Int32, _ url: URL) -> Bool {
            var held = stat(), found = stat()
            return fstat(descriptor, &held) == 0 && lstat(url.path, &found) == 0 &&
                held.st_dev == found.st_dev && held.st_ino == found.st_ino
        }
        let flags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
        let candidate = open(beside.path, flags), original = open(target.path, flags)
        var cleanup = candidate
        defer {
            if cleanup >= 0, stillThere(cleanup, beside) { try? files.removeItem(at: beside) }
            if candidate >= 0 { close(candidate) }
            if original >= 0 { close(original) }
        }
        guard candidate >= 0, original >= 0 else { return "could not open both helpers for the update" }
        if let error = fault(beside) { return "version \(version) was not used: \(error)" }
        guard isRunningBuild(target), stillThere(original, target), stillThere(candidate, beside) else {
            return "a helper changed while the update was being checked, so it was left alone"
        }
        guard renamex_np(beside.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
            return "the helper and version \(version) could not change places (\(String(cString: strerror(errno)))). The helper is as it was."
        }
        // Only delete the previous build on success. After a failed swap back, keep it recoverable.
        cleanup = -1
        let failure = fault(target)
        guard stillThere(original, beside) else {
            return "another install changed the previous helper during the swap. Check \(beside.lastPathComponent)."
        }
        let message: String
        if stillThere(candidate, target) {
            guard let failure else { cleanup = original; return nil }
            message = "version \(version) failed its check in place (\(failure))."
            if renamex_np(beside.path, target.path, UInt32(RENAME_SWAP)) == 0 {
                cleanup = candidate
                return "\(message) The helper is as it was."
            }
        } else {
            message = "the installed helper changed during the update and was left alone."
        }
        let backup = folder.appendingPathComponent("\(Toolkit.name) (previous).app")
        let saved = (try? files.moveItem(at: beside, to: backup)) == nil ? beside : backup
        return "\(message) The previous helper is at \(saved.lastPathComponent)."
    }

    /// Gives an app that came as an update of FCP Audio Master its new name, and removes a copy under the former name beside one that has it
    /// already. Call it as the very last thing before the helper quits, when no update went in and nothing runs: the program loses the place
    /// it was started from. Whether Final Cut is open makes no difference. macOS finds the app by its identifier, and the next command is
    /// served from the new place.
    ///
    /// Two copies in one folder come about when somebody runs the installer of an older version again, or when macOS did not let the
    /// installer throw the old one away. macOS then always starts the one with the shorter name, which is this one, also when it is the older
    /// one. So the other would stay for ever.
    static func settle() {
        let here = Bundle.main.bundleURL, folder = here.deletingLastPathComponent()
        let own = folder.appendingPathComponent(appName), former = folder.appendingPathComponent(formerAppName)
        // An installer or an update can have put another app here meanwhile. That one is not this one's to rename.
        guard reason == nil, isRunningBuild(here), let wanted = requirement() else { return }
        if here.lastPathComponent == formerAppName {
            // Not when there is something of the new name already.
            guard renamex_np(former.path, own.path, UInt32(RENAME_EXCL)) == 0 else { return }
            CaptionLog.note("“\(formerAppName)” is “\(appName)” from now on")
            tell(of: own, seconds: 5)
        } else if here.lastPathComponent == appName, signed(former, as: wanted),
                  let info = NSDictionary(contentsOf: former.appendingPathComponent("Contents/Info.plist")),
                  let version = info["CFBundleShortVersionString"] as? String,
                  supersedes(current, build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                             former: version, build: info["CFBundleVersion"] as? String),
                  (try? FileManager.default.removeItem(at: former)) != nil {
            CaptionLog.note("removed “\(formerAppName)” \(version) beside this one")
        }
    }

    /// Tells macOS where the app with the Services commands is.
    private static func tell(of app: URL, seconds: Double) {
        _ = run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", app.path], seconds: seconds)
        _ = run("/System/Library/CoreServices/pbs", ["-update"], seconds: seconds)
    }
}
