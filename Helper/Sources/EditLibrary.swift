import AppKit

/// Where the new project goes: a library, and an event in it.
struct EditHome: Equatable, Codable {
    var library: URL
    /// The event's name, which is that of its folder too.
    var event: String

    var folder: URL { library.appendingPathComponent(event, isDirectory: true) }
}

/// The library on disk: finding the event a project is in, and handing Final Cut a project file.
///
/// Nothing in here writes to a library. Final Cut does that itself when it takes the file in.
enum EditLibrary {
    /// A name as Final Cut and the drive take it. Final Cut allows no slash in the name of a project or an event: handed one, it
    /// puts up an alert and leaves the file. A colon is allowed, and stays one in the folder's name.
    static func stored(_ name: String) -> String { name.replacingOccurrences(of: "/", with: ":") }

    /// A name as it can be compared: accents can be spelled in two ways.
    static func plain(_ name: String) -> String { stored(name).precomposedStringWithCanonicalMapping }

    private static func folders(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private static let database = "CurrentVersion.fcpevent"

    private static func isStored(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(database).path) }

    /// The events of a library. Events and projects look alike on disk: a folder with a database in it.
    static func events(in library: URL) -> [URL] { folders(in: library).filter(isStored) }

    /// The names of the projects in an event, as they are on disk.
    static func projects(in event: URL) -> [String] { folders(in: event).filter(isStored).map(\.lastPathComponent) }

    /// The names of all projects in a library. One that was dragged into another event still has its name.
    static func names(in library: URL) -> [String] { events(in: library).flatMap(projects) }

    /// What a library calls itself. Every clip copied out of it says so too.
    static func identifier(of library: URL) -> String? {
        guard let data = try? Data(contentsOf: library.appendingPathComponent("Settings.plist")),
              let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return settings["libraryID"] as? String
    }

    /// When a project was last saved. Its database can have files of its own beside it that are written first.
    private static func saved(_ project: URL) -> Date {
        let files = (try? FileManager.default.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(database) }.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast
    }

    /// The event a project is in. `ids` are the libraries its clips name: with two libraries open, each can have a project of
    /// that name, and in the wrong one Final Cut would leave out every clip whose file is inside the other, without a word.
    ///
    /// In one library the same name can be there twice as well. Then the one that was saved last is the one at work. When no
    /// event has it, for example because it was only just made, the event that holds most of the footage is taken.
    static func home(of project: String, footage: [String], ids: Set<String> = [], in libraries: [URL]) -> EditHome? {
        let wanted = plain(project), own = libraries.filter { library in identifier(of: library).map(ids.contains) ?? false }
        // The event's name goes into the project file exactly as the drive spells it: "é" there is an e and an accent, and with the one
        // letter instead Final Cut makes a second event.
        let homes = (own.isEmpty ? libraries : own).flatMap { library in events(in: library).map { EditHome(library: library, event: $0.lastPathComponent) } }
        let found = homes.flatMap { home in folders(in: home.folder).filter { plain($0.lastPathComponent) == wanted && isStored($0) }.map { (home: home, saved: saved($0)) } }
        if let last = found.max(by: { $0.saved < $1.saved }) { return last.home }
        // Only now: every clip is looked for in every event, which are thousands of questions to the drive.
        let clips = Set(footage), counts = homes.map { home in
            (home: home, count: clips.filter { (try? FileManager.default.attributesOfItem(atPath: home.folder.appendingPathComponent($0).path)) != nil }.count)
        }
        if let best = counts.max(by: { $0.count < $1.count }), best.count > 0 { return best.home }
        return (own + libraries).first.map { EditHome(library: $0, event: "AI Edits") }
    }

    /// A name none of these projects has yet: "Phones – Edit Tech", then "Phones – Edit Tech 2".
    static func freeName(_ project: String, _ style: EditStyle, taken: [String]) -> String {
        // The drive does not tell small letters from capitals, so two such names would be one folder.
        let known = Set(taken.map { plain($0).lowercased() })
        // An edit of an edit is still named after the first project.
        let added = " – (\(EditStyle.allCases.map(\.title).joined(separator: "|")))( [0-9]+)?$"
        var base = stored(project).components(separatedBy: .controlCharacters).joined(separator: " ")
        while let range = base.range(of: added, options: .regularExpression), range.lowerBound > base.startIndex { base = String(base[..<range.lowerBound]) }
        // A file name holds 255 bytes, and this one gets a date behind it.
        while base.utf8.count > 180 { base.removeLast() }
        base = base.trimmingCharacters(in: .whitespaces)
        let first = "\(base.isEmpty ? "Project" : base) – \(style.title)"
        guard known.contains(plain(first).lowercased()) else { return first }
        return "\(first) \((2...).first { !known.contains(plain("\(first) \($0)").lowercased()) } ?? 2)"
    }

    /// Whether the title captions are made with is on this Mac, where the running editor looks for it: the sandboxed edition
    /// has a Movies folder of its own.
    static func hasTitle(for editor: String?) -> Bool {
        let files = FileManager.default, home = files.homeDirectoryForCurrentUser
        let container = home.appendingPathComponent("Library/Containers/\(editor ?? "")/Data")
        let own = files.fileExists(atPath: container.appendingPathComponent("Movies").path) ? container : home
        return files.fileExists(atPath: own.appendingPathComponent("Movies/Motion Templates.localized" + TitleArchive.effectID.dropFirst()).path)
    }

    // MARK: Checking a project file

    /// Final Cut's own description of what a project file may look like, which it brings along. Nil when this edition keeps it
    /// somewhere else: then only `fault` looks at the file.
    static func description(in application: URL?) -> URL? {
        guard let folder = application?.appendingPathComponent("Contents/Frameworks", isDirectory: true) else { return nil }
        let others = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
        for framework in [folder.appendingPathComponent("Interchange.framework")] + others {
            for place in ["Versions/A/Resources", "Resources"] {
                let file = framework.appendingPathComponent(place).appendingPathComponent("FCPXMLv1_11.dtd")
                if FileManager.default.fileExists(atPath: file.path) { return file }
            }
        }
        return nil
    }

    /// Holds a project file against that description, and says in a few words what is wrong with it. A file with a mistake must
    /// never reach Final Cut: it puts up an alert, and nobody can work until that is closed.
    static func check(_ document: String, against description: URL?) throws {
        func refuse(_ why: String) -> CaptionError { CaptionError(String(why.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(100))) }
        let read: XMLDocument
        do { read = try XMLDocument(data: Data(document.utf8), options: [.nodeLoadExternalEntitiesNever]) } catch { throw refuse(error.localizedDescription) }
        if let fault = fault(in: read) { throw refuse(fault) }
        guard let description, let form = try? XMLDTD(contentsOf: description, options: [.nodeLoadExternalEntitiesNever]) else { return }
        form.name = "fcpxml"
        read.dtd = form
        do { try read.validate() } catch { throw refuse(error.localizedDescription) }
    }

    /// What is wrong with a project file that the description does not tell, or that nobody else would when there is none:
    /// something it points to is missing or of another kind, a time cannot be read, the clips do not follow each other.
    static func fault(in document: XMLDocument) -> String? {
        guard let root = document.rootElement(), root.name == "fcpxml" else { return "not a project file" }
        func seconds(_ element: XMLElement, _ name: String) -> Double? { element.attribute(forName: name)?.stringValue.flatMap(Self.seconds) }
        /// What an element's `ref` has to lead to, where only one thing will do.
        let wanted = ["asset-clip": "asset", "title": "effect", "filter-video": "effect", "filter-audio": "effect", "text-style": "text-style-def"]
        var kinds = [String: String](), pointers = [(from: String, to: String, wanted: String?)](), problem: String?
        func look(_ element: XMLElement) {
            guard problem == nil else { return }
            let kind = element.name ?? ""
            for attribute in element.attributes ?? [] {
                let value = attribute.stringValue ?? ""
                switch attribute.name {
                case "id":
                    if kinds[value] != nil { problem = "\(value) is there twice" }
                    kinds[value] = kind
                case "format": pointers.append((kind, value, "format"))
                case "ref": pointers.append((kind, value, wanted[kind]))
                case "offset", "start", "duration", "frameDuration", "tcStart":
                    if Self.seconds(value) == nil { problem = "\(kind) has the \(attribute.name ?? "time") “\(value)”" }
                default: break
                }
            }
            // A still picture's file has no length. Everything in the timeline has one.
            if kind != "asset", let length = seconds(element, "duration"), length <= 0 { problem = problem ?? "\(kind) without a length" }
            for child in element.children ?? [] { if let child = child as? XMLElement { look(child) } }
        }
        look(root)
        if let problem { return problem }
        if let lost = pointers.first(where: { kinds[$0.to] == nil || ($0.wanted != nil && kinds[$0.to] != $0.wanted) }) { return "\(lost.from) points to \(lost.to), which is not there" }
        for name in ((try? root.nodes(forXPath: "event/@name | event/project/@name")) ?? []).compactMap(\.stringValue)
        where name.contains(where: { $0 == "/" || $0.isNewline }) { return "a name Final Cut does not allow, “\(name)”" }
        guard let clips = (try? root.nodes(forXPath: "event/project/sequence/spine/*")) as? [XMLElement], !clips.isEmpty else { return "no clips in it" }
        var next: Double?
        for clip in clips where clip.name != "transition" {
            guard let offset = seconds(clip, "offset"), let length = seconds(clip, "duration") else { return "a clip without a place" }
            if let next, abs(offset - next) > 0.0001 { return String(format: "a clip at %.3f s where %.3f s was due", offset, next) }
            next = offset + length
        }
        return nil
    }

    /// A time as project files write it: "1210/60s", "3600s".
    static func seconds(_ time: String) -> Double? {
        guard time.hasSuffix("s") else { return nil }
        let numbers = time.dropLast().split(separator: "/", omittingEmptySubsequences: false).map { Int64($0) }
        guard let top = numbers.first, let top else { return nil }
        if numbers.count == 1 { return Double(top) }
        guard numbers.count == 2, let bottom = numbers[1], bottom > 0 else { return nil }
        return Double(top) / Double(bottom)
    }

    // MARK: Handing it over

    /// Final Cut, as far as it is needed for that.
    struct Editor {
        var isRunning: @MainActor () -> Bool = { FinalCut.running != nil }
        /// The window that keeps it from working, if it has one open.
        var blocking: @MainActor () -> String? = { (try? FinalCut())?.blockingWindow }
        /// Gives it a file to import. It stays in the background and asks nothing, since the file names its library.
        var take: @MainActor (URL) async throws -> Void = { file in
            guard let application = FinalCut.running?.bundleURL else { throw CaptionError("Final Cut Pro is not open.") }
            let open = NSWorkspace.OpenConfiguration()
            open.activates = false
            open.addsToRecentItems = false
            open.promptsUserIfNeeded = false
            _ = try await NSWorkspace.shared.open([file], withApplicationAt: application, configuration: open)
        }
    }

    enum Handover: Equatable {
        /// The new project is in its event.
        case arrived
        /// Final Cut is closed, or was closed over it.
        case closed
        case refused
        /// It has the file, and nothing has come of it within the time. With the window it has open, if any.
        case waiting(String?)
    }

    /// Hands a project file over and waits until the project is in its event.
    ///
    /// macOS says at once that an app has a file, also when the app is busy or has a window open, and never what came of it
    /// (tried with an app made for that). So the event is looked at. After a no the project gets a few seconds more, because a
    /// Final Cut that was only slow to answer still takes it in.
    @MainActor
    static func hand(_ file: URL, _ project: String, to home: EditHome, through editor: Editor = Editor(), within seconds: Double = 90) async -> Handover {
        guard editor.isRunning() else { return .closed }
        var isRefused = false
        let asked = Task { @MainActor in do { try await editor.take(file) } catch { isRefused = true } }
        defer { asked.cancel() }
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        var ends = now() + seconds, isLate = false
        while now() < ends {
            if await holds(home, project) { return .arrived }
            guard editor.isRunning() else { return .closed }
            if isRefused, !isLate { isLate = true; ends = min(ends, now() + 10) }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if await holds(home, project) { return .arrived }
        return isRefused ? .refused : .waiting(editor.blocking())
    }

    /// Whether the project is in its event by now. Looked up away from the main thread, since the library can be on a slow drive.
    static func holds(_ home: EditHome, _ project: String) async -> Bool {
        projects(in: home.folder).contains { plain($0) == plain(project) }
    }
}
