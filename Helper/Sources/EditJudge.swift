import Foundation
import os

/// Whoever reads the transcript and says what stays.
///
/// A cut is a question of meaning: whether "this one shows a picture" and "this one actually works" are the same line said
/// twice, whether a question gets its answer, whether a joke has landed. A language model sees that and a rule does not. Tried
/// against the author's own cuts of nine finished videos: with a model 89 % of the time was decided as the author had, with
/// the best rules learned from the same footage 83 %. What is left are lines that could go either way. A longer think, a
/// second reading, three answers put to the vote and examples from other videos did not change that.
///
/// The models come from command-line tools the editor has installed and signed in to. Only text goes out: what was said, the
/// names of the clips and the editor's note. No sound, no picture. Without such a tool, or when the editor wants nothing to
/// leave the Mac, `EditModel` decides.
enum EditJudge {
    enum Mind: String, CaseIterable, Codable {
        case claude, codex, own

        /// As the window names it.
        var title: String {
            switch self {
            case .claude: return "Claude"
            case .codex: return "ChatGPT (Codex)"
            case .own: return "This Mac only"
            }
        }

        /// The program on this Mac that asks, and whom it asks.
        var program: String { self == .codex ? "Codex" : "Claude Code" }
        var service: String { self == .codex ? "ChatGPT" : "Claude" }
    }

    // MARK: What can go wrong

    /// What keeps a tool from answering, in words for the editor: what the matter is, and what to do about it. The message on
    /// the screen has room for some ninety characters.
    struct Trouble: LocalizedError, Equatable {
        enum Kind: Equatable {
            /// Not there, does not start, older than the options it is called with.
            case gone, start, update
            /// Not signed in. `app` is the application the tool came with, if it did.
            case sign(app: String?)
            /// The plan is used up, with the time it is back when the tool says it.
            case plan(until: String?)
            case credit, busy, offline, long, late, refusal, unread
            case other(String)
        }
        var mind: Mind
        var kind: Kind

        var errorDescription: String? {
            let program = mind.program, service = mind.service
            switch kind {
            case .gone: return "\(program) is not on this Mac any more."
            case .start: return "\(program) could not be started. Install it again."
            case .update: return mind == .claude ? "Claude Code is too old for this. Type “claude update” in Terminal." : "Codex is too old for this. Install the newest one."
            case .sign(let app?): return "\(program) is not signed in. Open the \(app) app and sign in there."
            case .sign(nil): return "\(program) is not signed in. Type “\(mind == .claude ? "claude auth login" : "codex login")” in Terminal."
            case .plan(let until): return "Your \(service) plan is used up \(until.map { "until \($0)" } ?? "for now")."
            case .credit: return "The account \(program) is signed in to has no credit left."
            case .busy: return "\(service) is too busy at the moment."
            case .offline: return "\(service) could not be reached. Check the internet connection."
            case .long: return "There is more talk in these clips than \(service) can read at once. Select a part of them."
            case .late: return "\(service) took too long to answer."
            case .refusal: return "\(service) declined to work on what was said in these clips."
            case .unread: return "\(service) gave no answer that can be used."
            case .other(let words): return "\(service) did not answer: \(words)"
            }
        }

        /// Whether it would be the same again a few seconds later.
        var isLasting: Bool {
            switch kind {
            case .busy, .offline, .late, .unread, .other: return false
            default: return true
            }
        }
    }

    /// What a tool's complaint comes to. The words are those the tools used when each of these was brought about on purpose, in
    /// December 2026, and a few more that are written in them. Anything else is passed on as it is.
    static func trouble(_ said: String, app: String? = nil) -> Trouble.Kind {
        let words = said.split(whereSeparator: \.isWhitespace).joined(separator: " "), plain = words.lowercased()
        func has(_ signs: String...) -> Bool { signs.contains { plain.contains($0) } }
        /// The number the service answered with, on its own and not as a part of something longer.
        func has(status numbers: String) -> Bool { plain.range(of: #"\b(\#(numbers))\b"#, options: .regularExpression) != nil }
        if has("unknown option", "unexpected argument", "unrecognized") { return .update }
        // It advises to "sign in again" here too, but two that renew one sign-in at the same time are done in a moment.
        if has("another claude code process") { return .other(words) }
        if has("not logged in", "run /login", "invalid api key", "log in again", "sign in again", "failed to authenticate:") || has(status: "401") { return .sign(app: app) }
        // "Server is temporarily limiting requests (not your usage limit)".
        if has("rate limit", "temporarily limiting") { return .busy }
        if has("prompt is too long", "context window", "context limit") { return .long }
        if has("hit your", "usage limit", "limit reached", "out of extra usage", "out of usage credits") {
            // "resets 7:49am (Europe/Berlin)", "try again at 7:52 AM."
            let time = words.range(of: #"(?<=resets |resets at |try again at )(?!at )[^(|·]{2,30}?(?=\s*([(|·]|\.?$))"#, options: [.regularExpression, .caseInsensitive])
            return .plan(until: time.map { String(words[$0]) })
        }
        if has("credit balance", "quota exceeded", "insufficient_quota") { return .credit }
        if has("usage policy") { return .refusal }
        if has("connection", "connect to", "error sending request", "network", "timed out") { return .offline }
        if has("overloaded", "at capacity", "internal server error") || has(status: "429|500|502|503|504|529") { return .busy }
        return words.isEmpty ? .unread : .other(words)
    }

    /// The line that says what went wrong: the last one marked as an error, or else the last there is. Codex writes down the
    /// whole question before it, so nothing further up is looked at. Somebody in the footage may well say "not logged in".
    static func complaint(_ errors: String) -> String {
        let plain = errors.replacingOccurrences(of: #"\x1B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        let lines = plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.last { $0.lowercased().hasPrefix("error") } ?? lines.last ?? ""
    }

    // MARK: Tools

    /// Where command-line tools are. A program macOS starts knows only the system's own folders, and every way to install a tool
    /// has a place of its own: the makers' installers, npm, the other package managers, and the programs that keep several
    /// versions of Node side by side.
    static func folders(home: URL = FileManager.default.homeDirectoryForCurrentUser, brew: [String] = ["/opt/homebrew", "/usr/local"]) -> [String] {
        func inHome(_ places: String...) -> [String] { places.map { home.path + "/" + $0 } }
        /// What is in a folder, the newest version first.
        func versions(in folder: String, named start: String = "") -> [String] {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix(start) && !$0.hasPrefix(".") }
            return names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { folder + "/" + $0 }
        }
        var list = inHome(".local/bin", ".claude/local")
        // npm can be told to keep its tools anywhere.
        for line in ((try? String(contentsOf: home.appendingPathComponent(".npmrc"), encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")) }
            guard parts.count == 2, parts[0] == "prefix" else { continue }
            list.append(parts[1].replacingOccurrences(of: #"^(~|\$\{HOME\}|\$HOME)(?=/)"#, with: NSRegularExpression.escapedTemplate(for: home.path), options: .regularExpression) + "/bin")
        }
        list += inHome(".npm-global/bin", ".npm-packages/bin", ".bun/bin", ".volta/bin", "Library/pnpm", "Library/pnpm/bin", ".yarn/bin", ".asdf/shims", ".local/share/mise/shims", ".nodenv/shims", "n/bin", "bin", ".nix-profile/bin")
        list += brew.map { $0 + "/bin" } + ["/opt/local/bin"]
        list += inHome(".nvm/versions/node").flatMap { versions(in: $0) }.map { $0 + "/bin" }
        list += inHome(".local/share/fnm", "Library/Application Support/fnm", ".fnm").flatMap { versions(in: $0 + "/node-versions") }.map { $0 + "/installation/bin" }
        // Homebrew keeps a Node of a certain version out of its common folder, where only a shell that was told finds it.
        list += brew.flatMap { versions(in: $0 + "/opt", named: "node") }.map { $0 + "/bin" }
        return list + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    }

    /// Everywhere a tool is, the likeliest place first. One named in the settings (`claudeTool`, `codexTool`) is the only one.
    static func tools(_ mind: Mind, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        guard mind != .own else { return [] }
        func isTool(_ path: String) -> Bool {
            var isFolder: ObjCBool = false
            // A folder counts as executable too.
            return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: path)
        }
        if let set = UserDefaults.standard.string(forKey: mind.rawValue + "Tool"), isTool(set) { return [URL(fileURLWithPath: set)] }
        var places = folders(home: home).map { $0 + "/" + mind.rawValue }
        // The ChatGPT app brings a Codex of its own, as the Codex app did before it.
        if mind == .codex { for apps in ["/Applications", home.path + "/Applications"] { places += ["ChatGPT.app/Contents/Resources/codex-cli/bin/codex", "Codex.app/Contents/Resources/codex"].map { apps + "/" + $0 } } }
        return places.filter(isTool).map { URL(fileURLWithPath: $0) }
    }

    /// The one to ask: the one `ready` has settled on, or the first there is.
    static func tool(_ mind: Mind) -> URL? {
        let places = tools(mind)
        return standings[mind].flatMap { places.contains($0.tool) ? $0.tool : nil } ?? places.first
    }

    /// For `--check`: which tools are on this Mac. Whether they are signed in is asked when an edit starts.
    static var state: String {
        let found = [Mind.claude, .codex].filter { tool($0) != nil }.map(\.program)
        return found.isEmpty ? "For edits, neither Claude Code nor Codex was found: Edit Tech decides on this Mac alone, and Edit Vlog needs one of them." : "For edits, \(found.joined(separator: " and ")) \(found.count == 1 ? "is" : "are") on this Mac."
    }

    // MARK: Who can be asked

    /// What was found out about a tool.
    struct Standing: Equatable {
        var tool: URL
        var version: String?
        /// What keeps it from being asked.
        var trouble: Trouble?
        /// Whether every question is paid for by itself: with an API key, and not by a plan.
        var isMetered = false
    }

    private static let known = OSAllocatedUnfairLock(initialState: [Mind: Standing]())
    /// As the last call of `ready` found them.
    static var standings: [Mind: Standing] { known.withLock { $0 } }

    /// The oldest versions that are asked. Claude Code before this one deleted conversations older than a month when it was
    /// called as it is here, whatever its owner had set, and the ones long before it do not know the options or go round in
    /// circles when the service is down. Codex before this one takes "agents.enabled" for the name of a helper, and refuses
    /// the whole call.
    static let oldest: [Mind: String] = [.claude: "2.1.101", .codex: "0.145.0"]
    /// One that does not say its version gets the benefit of the doubt.
    private static func isOld(_ mind: Mind, _ version: String?) -> Bool { version.map { Updater.isNewer(oldest[mind] ?? $0, than: $0) } ?? false }

    /// The version in what a tool says of itself: "2.1.357 (Claude Code)", "codex-cli 0.169.0".
    static func version(in said: String) -> String? {
        said.range(of: #"(?m)^(codex(-cli)? )?v?\d+\.\d+\.\d+"#, options: .regularExpression).map { String(said[$0].drop { !$0.isNumber }) }
    }

    /// The ones that are here and signed in, the best first. The window waits for it, so it takes a few seconds at most: both
    /// tools say so at once and for free. One that cannot say it, or not in time, is taken to be ready.
    static func ready(within seconds: Double = 6) async -> [Mind] {
        let here = [Mind.claude, .codex].map { ($0, tools($0)) }.filter { !$0.1.isEmpty }
        let (answers, said) = AsyncStream.makeStream(of: (Mind, Standing).self)
        // On their own, and not stopped when the time is up: one that is just renewing its sign-in could lose it.
        for (mind, tools) in here { Task { said.yield((mind, await look(at: mind, tools))) } }
        let limit = Task { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); said.finish() }
        var found = [Mind: Standing]()
        if !here.isEmpty { for await (mind, standing) in answers { found[mind] = standing; if found.count == here.count { break } } }
        limit.cancel()
        known.withLock { [found] in $0 = found }
        return here.map(\.0).filter { found[$0]?.trouble == nil } + [.own]
    }

    /// Asks a tool about itself. Of several the first counts that is new enough: whoever goes from one way of installing to
    /// another leaves the old copy behind, and that is found first as often as not.
    private static func look(at mind: Mind, _ tools: [URL]) async -> Standing {
        var lacking: Standing?
        for tool in tools {
            guard let said = await words(tool, ["--version"]) else {
                lacking = lacking ?? Standing(tool: tool, trouble: Trouble(mind: mind, kind: .start))
                continue
            }
            let version = version(in: said)
            if isOld(mind, version) {
                lacking = Standing(tool: tool, version: version, trouble: Trouble(mind: mind, kind: .update))
                continue
            }
            let state = (await words(tool, mind == .claude ? ["auth", "status"] : ["login", "status"]) ?? "").lowercased().filter { !$0.isWhitespace }
            let isOut = state.contains("\"loggedin\":false") || state.contains("notloggedin")
            // Codex used to say "Logged in using an API key", and now says "API key configured".
            return Standing(tool: tool, version: version, trouble: isOut ? Trouble(mind: mind, kind: .sign(app: app(of: tool))) : nil,
                            isMetered: ["\"authmethod\":\"api", "\"authmethod\":\"third", "usinganapikey", "apikeyconfigured"].contains { state.contains($0) })
        }
        return lacking ?? Standing(tool: tools[0])
    }

    /// The application a tool came with: "ChatGPT".
    static func app(of tool: URL) -> String? { tool.pathComponents.first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) } }

    /// What a tool answers to a short question about itself. Nil when it does not run at all, or never comes to an answer. One
    /// whose file is damaged, or whose maker's signature is not valid any more, macOS ends or holds before its first step.
    private static func words(_ tool: URL, _ arguments: [String]) async -> String? {
        await withFolder { room in
            let output = room.appendingPathComponent("out.txt"), errors = room.appendingPathComponent("errors.txt")
            guard let status = try? await launch(tool, arguments, in: room, input: nil, output: output, errors: errors, within: 60), ![126, 127, SIGKILL].contains(status) else { return nil }
            return text(of: output) + "\n" + text(of: errors)
        }
    }

    // MARK: The question

    /// The answer's form. `keep` is text and not a list: a thousand numbers one by one take many times as long to write.
    static let schema = """
    {"type":"object","additionalProperties":false,"required":["keep","once","hold","cold_open","cold_open_others","unsure","careful"],"properties":{\
    "keep":{"type":"string","description":"every phrase that is in the video, as ids and ranges in shooting order: 3-7,9,12-14"},\
    "once":{"type":"array","description":"finished lines that were said only once and are cut all the same","items":{"type":"object","additionalProperties":false,"required":["ids","why"],"properties":{"ids":{"type":"string"},"why":{"type":"string","description":"at most eight words"}}}},\
    "hold":{"type":"array","description":"places where the picture runs on without words after a kept phrase","items":{"type":"object","additionalProperties":false,"required":["after","seconds"],"properties":{"after":{"type":"integer"},"seconds":{"type":"number"}}}},\
    "cold_open":{"type":"string","description":"ids of the one or two neighboring phrases that would make the best cold open, or empty"},\
    "cold_open_others":{"type":"string","description":"ids of two or three other single phrases that would also do as a cold open, separated by commas"},\
    "unsure":{"type":"string","description":"ids where the decision was close"},\
    "careful":{"type":"array","description":"kept phrases that say something private aloud which the creator may want to bleep before publishing: a street, apartment or phone number, a license plate, an account name, a password, an employer, the full name of a private person","items":{"type":"object","additionalProperties":false,"required":["ids","why"],"properties":{"ids":{"type":"string"},"why":{"type":"string","description":"at most eight words"}}}}}}
    """

    /// What the tool is told about how the author cuts. It rides in the app; a file of the same name in the helper's folder in
    /// Application Support comes after it, for things that hold for one editor only.
    static func guide(_ style: EditStyle, note: String = "", bundle: Bundle = .main) throws -> String {
        let name = "edit-\(style.rawValue)"
        guard let file = bundle.url(forResource: name, withExtension: "md"), let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw CaptionError("FCP Audio Master is incomplete. Reinstall it.")
        }
        var whole = text
        if let own = try? String(contentsOf: notes(style), encoding: .utf8), !own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            whole += "\n\nWHAT THIS EDITOR ADDS. It counts for more than the rules above.\n" + own
        }
        if !note.isEmpty { whole += "\n\nWHAT THE EDITOR SAYS ABOUT THIS VIDEO. It counts for more than everything above.\n" + note + "\n" }
        return whole
    }

    /// The editor's own additions.
    static func notes(_ style: EditStyle) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FCP Audio Master/edit-\(style.rawValue).md")
    }

    // MARK: The answer

    /// Phrase numbers in an answer, however they are written: "3-7,9", "3 – 7", "[3-7]", "7-3", a number by itself or a list.
    /// Each of those was a line lost without a word before.
    static func numbers(_ value: Any?, upTo last: Int) -> [Int] {
        if let list = value as? [Any] { return list.flatMap { numbers($0, upTo: last) } }
        guard let text = (value as? String) ?? (value as? NSNumber)?.stringValue else { return [] }
        let ranges = text.replacing(#/(\d+)\s*(?:[-‐‑‒–—−]|\bto\b|\.\.+|…)\s*#?(\d+)/#) { match in
            // A number too long to be read is past the last line in any case.
            let ends = [match.1, match.2].map { Int($0) ?? .max }
            return "\(ends.min()!)-\(ends.max()!)"
        }
        return EditDecision.numbers(ranges.replacing(#/[^\d-]+/#, with: ","), upTo: last)
    }

    /// Reads an answer. Throws when it keeps nothing.
    static func decision(from answer: [String: Any], upTo last: Int) throws -> EditDecision {
        func numbers(_ value: Any?) -> [Int] { Self.numbers(value, upTo: last) }
        var decision = EditDecision()
        decision.keep = Set(numbers(answer["keep"]))
        guard !decision.keep.isEmpty else {
            throw CaptionError((answer["keep"] as? String)?.isEmpty == false ? "The answer could not be read." : "Nothing in these clips was found worth keeping.")
        }
        // First of all the teaser, because what the video promises there has to come. It is a line or two: anything longer is a
        // misunderstanding. And it is not the beginning, which would be seen twice in a row.
        let opening = Set(numbers(answer["cold_open"])).sorted()
        if opening.count <= 6, let first = opening.first, let end = opening.last, end - first < 10, !decision.keep.sorted().prefix(3).contains(first) {
            decision.opening = opening
            decision.keep.formUnion(opening)
        }
        // One that is not in the video could not be copied out of it.
        var others = Set(decision.opening)
        decision.openings = Array(numbers(answer["cold_open_others"]).filter { decision.keep.contains($0) && others.insert($0).inserted }.prefix(3))
        func list(_ name: String, kept: Bool) -> [EditDecision.Cut] {
            var named = Set<Int>()
            return (answer[name] as? [[String: Any]] ?? []).compactMap { item in
                let ids = numbers(item["ids"]).filter { decision.keep.contains($0) == kept && named.insert($0).inserted }
                // The reason goes on a marker in the timeline, which has room for a line.
                let why = (item["why"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return ids.isEmpty ? nil : .init(ids: ids, why: why.count > 120 ? why.prefix(120).trimmingCharacters(in: .whitespaces) + "…" : why)
            }
        }
        decision.once = list("once", kept: false)
        decision.careful = list("careful", kept: true)
        for hold in answer["hold"] as? [[String: Any]] ?? [] {
            guard let after = numbers(hold["after"]).first, decision.keep.contains(after) else { continue }
            let seconds = (hold["seconds"] as? NSNumber)?.doubleValue ?? (hold["seconds"] as? String).flatMap(Double.init) ?? 0
            if seconds > 0 { decision.hold[after] = min(seconds, 8) }
        }
        decision.unsure = Set(numbers(answer["unsure"]))
        return decision
    }

    /// Puts the transcript to a tool. Takes minutes: a shoot of an hour and a half is some thirty thousand words of reading and
    /// a good deal of thinking.
    static func ask(_ mind: Mind, guide: String, transcript: String, upTo last: Int, within seconds: Double = 900) async throws -> EditDecision {
        try decision(from: try await answer(mind, instructions: guide, text: transcript, form: schema, within: seconds), upTo: last)
    }

    // MARK: Reading captions over

    /// A caption as it is read over: what was heard, and where, so that the talk around it can be found in the transcript.
    struct Line: Equatable {
        /// The recording, counted from 0, and the second in it.
        var recording: Int
        var second: Double
        var text: String
    }

    static let readingForm = """
    {"type":"object","additionalProperties":false,"required":["fixes"],"properties":{"fixes":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["n","text"],"properties":{"n":{"type":"integer"},"text":{"type":"string"}}}}}}
    """

    static let readingRules = """
    You proofread captions of a video. They were made by a speech recognizer from quiet or distant voices, and some words are misheard. You get the transcript of everything that was recorded, and a numbered list of captions with the clip and second they belong to.
    Correct a caption when the talk around it makes clear what was really said: a word that makes no sense there but sounds like one that does, a name or product that is written right elsewhere, a phrase that is a known saying. Keep the speaker's grammar, slang, swearing and fillers. Never make a line smoother, never add what was not said, never guess when several readings are possible. The number of words stays nearly the same, because the caption has to match the sound. Stars inside a word stay as they are.
    Return only the captions you change, with their number and the full corrected text.
    """

    /// Reads captions over with the whole transcript in view, and gives the new wording of those with a word misheard, by
    /// their place in the list. That "a case made of letter" is leather cannot be told from the sound alone.
    ///
    /// Tried on 390 captions of two finished vlogs, against what the author had written there in the end: of 41 that were
    /// changed, 33 came closer to the author's and 1 moved away.
    static func proofread(_ mind: Mind, _ lines: [Line], transcript: String, within seconds: Double = 240) async throws -> [Int: String] {
        guard !lines.isEmpty else { return [:] }
        let list = lines.enumerated().map { "\($0.offset + 1). [clip \($0.element.recording + 1), \(String(format: "%.1f", $0.element.second))] \($0.element.text.split(whereSeparator: \.isWhitespace).joined(separator: " "))" }
        let answer = try await answer(mind, instructions: readingRules, text: transcript + "\n\nCAPTIONS\n" + list.joined(separator: "\n") + "\n", form: readingForm, within: seconds)
        return fixes(from: answer, for: lines.map(\.text))
    }

    /// The new wordings that can be believed. One with many words more or fewer is a retelling and would not fit the sound, and
    /// one with new stars in it has cleaned up the speaker's language.
    static func fixes(from answer: [String: Any], for texts: [String]) -> [Int: String] {
        (answer["fixes"] as? [[String: Any]] ?? []).reduce(into: [:]) { found, item in
            guard let number = numbers(item["n"], upTo: texts.count).first, let text = item["text"] as? String else { return }
            /// The words, without anything that is neither written nor seen.
            func words(_ text: String) -> [String] {
                text.split(whereSeparator: \.isWhitespace).map { String(String.UnicodeScalarView($0.unicodeScalars.filter { ![.control, .unassigned, .privateUse].contains($0.properties.generalCategory) })) }.filter { !$0.isEmpty }
            }
            // The number and the place in front, given back with the text.
            let bare = text.replacingOccurrences(of: #"^\s*(\#(number)\.\s+)?(\[clip [^\]]*\]\s*)?"#, with: "", options: .regularExpression)
            let old = words(texts[number - 1]), new = words(old.first == "\(number)." ? text : bare)
            func stars(_ words: [String]) -> Int { words.joined().filter { $0 == "*" }.count }
            guard !new.isEmpty, abs(new.count - old.count) <= max(2, old.count * 2 / 5), stars(new) <= stars(old), new != old else { return }
            found[number - 1] = new.joined(separator: " ")
        }
    }

    // MARK: Asking a tool

    /// Codex comes with a shell, the internet, helpers of its own and every tool server its owner has set up, some of them signed
    /// in to the owner's accounts. All of that is left out. The transcript is what people said in front of a camera, and nothing
    /// that was said there may set anything in motion. Without a network Codex would also wait for one forever.
    private static let bare = ["--ignore-user-config", "--ignore-rules"] + [
        "features.shell_tool=false", "features.unified_exec=false", "features.apps=false", "features.plugins=false", "features.multi_agent=false", "agents.enabled=false",
        "features.goals=false", "features.hooks=false", "features.view_image=false", "features.sleep_tool=false", "features.image_generation=false", "web_search=\"disabled\"",
        "project_doc_max_bytes=0", "skills.include_instructions=false", "features.unbounded_connection_retries=false",
    ].flatMap { ["-c", $0] }

    /// The files of one question.
    private struct Papers {
        var folder: URL
        private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        var rules: URL { file("rules.txt") }
        var form: URL { file("form.json") }
        var question: URL { file("question.txt") }
        var output: URL { file("out.json") }
        var errors: URL { file("errors.txt") }
        var answer: URL { file("answer.json") }
        /// Where the tool is started: an empty folder. It takes that one for a project and looks around in it.
        var room: URL { folder.appendingPathComponent("room", isDirectory: true) }
    }

    /// Puts a question to a tool and gives its answer, in the form asked for.
    private static func answer(_ mind: Mind, instructions: String, text: String, form: String, within seconds: Double) async throws -> [String: Any] {
        func trouble(_ kind: Trouble.Kind) -> Trouble { Trouble(mind: mind, kind: kind) }
        guard let tool = tool(mind) else { throw trouble(.gone) }
        // One that was too slow for `ready` was not looked at yet, and what an old one does with these options is not harmless.
        var version = standings[mind]?.version
        if version == nil {
            let said = await words(tool, ["--version"])
            try Task.checkCancellation()
            guard let said else { throw trouble(.start) }
            version = Self.version(in: said)
        }
        guard !isOld(mind, version) else { throw trouble(.update) }
        let set = UserDefaults.standard
        return try await withFolder { folder in
            let papers = Papers(folder: folder)
            try FileManager.default.createDirectory(at: papers.room, withIntermediateDirectories: true)
            /// Asks once, and gives how that ended and what the tool complained of.
            func run(_ arguments: [String], more: [String: String] = [:]) async throws -> (status: Int32, errors: String) {
                do {
                    let status = try await launch(tool, arguments, more: more, in: papers.room, input: papers.question, output: papers.output, errors: papers.errors, within: seconds)
                    return (status, complaint(Self.text(of: papers.errors)))
                } catch is Late { throw trouble(.late) } catch is CancellationError { throw CancellationError() } catch { throw trouble(.start) }
            }
            func failure(_ status: Int32, _ said: String) -> Trouble { trouble(status == 126 || status == 127 ? .start : Self.trouble(said, app: app(of: tool))) }

            guard mind == .claude else {
                try (instructions + "\n\nTHE TRANSCRIPT\n\nAnswer with the JSON only. Do not run any commands.\n" + text).write(to: papers.question, atomically: true, encoding: .utf8)
                try form.write(to: papers.form, atomically: true, encoding: .utf8)
                var arguments = ["exec", "--skip-git-repo-check", "-s", "read-only", "--ephemeral"] + bare + ["-c", "model_reasoning_effort=\(set.string(forKey: "codexEffort") ?? "high")", "--output-schema", papers.form.path, "-o", papers.answer.path]
                if let model = set.string(forKey: "codexModel") { arguments += ["-m", model] }
                // One of its owner's settings has to come along: that the sign-in is in the Keychain. Without it Codex looks for a file,
                // finds none, and says to sign in again and again.
                let place = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path + "/.codex"
                let settings = (try? String(contentsOfFile: place + "/config.toml", encoding: .utf8)) ?? ""
                if let store = settings.firstMatch(of: #/(?m)^\s*(cli_auth_credentials_store\s*=\s*"\w+")/#) { arguments += ["-c", String(store.1)] }
                let (status, errors) = try await run(arguments + ["-"])
                if let answer = object(in: papers.answer) { return answer }
                throw status == 0 ? trouble(.unread) : failure(status, errors)
            }

            try text.write(to: papers.question, atomically: true, encoding: .utf8)
            // In a file and not on the command line, which everybody who uses this Mac can read.
            try instructions.write(to: papers.rules, atomically: true, encoding: .utf8)
            /// `settings` says which of its owner's settings the tool goes by.
            func asked(settings: String, more: [String: String] = [:]) async throws -> [String: Any] {
                var arguments = ["-p", "--output-format", "json", "--json-schema", form, "--system-prompt-file", papers.rules.path, "--tools", "", "--no-session-persistence",
                                 "--setting-sources", settings, "--disable-slash-commands", "--strict-mcp-config", "--effort", set.string(forKey: "editEffort") ?? "high"]
                if let model = set.string(forKey: "claudeModel") { arguments += ["--model", model] }
                let (status, errors) = try await run(arguments, more: more)
                guard let object = object(in: papers.output) else { throw failure(status, errors) }
                if let answer = object["structured_output"] as? [String: Any] { return answer }
                // Its troubles come as an answer in words. Without one, what it wrote is an answer in the wrong form.
                guard object["is_error"] as? Bool == true, (object["subtype"] as? String)?.contains("structured_output") != true else { throw trouble(.unread) }
                throw failure(0, object["result"] as? String ?? (object["errors"] as? [String])?.last ?? "")
            }
            do { return try await asked(settings: "") } catch let first as Trouble {
                // A key or a company's gateway can be a part of the owner's settings, and is not seen without them. They come with
                // everything else that is set there, except in the mode for finding faults, which newer versions have.
                guard case .sign = first.kind, let version, !Updater.isNewer("2.1.169", than: version) else { throw first }
                return try await asked(settings: "user", more: ["CLAUDE_CODE_SAFE_MODE": "1"])
            }
        }
    }

    /// An answer in a file. With "verbose output" switched on in its settings Claude Code gives a list of everything that
    /// happened, and the answer is the last of it.
    private static func object(in file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file), let whole = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return whole as? [String: Any] ?? (whole as? [[String: Any]])?.last { $0["type"] as? String == "result" }
    }

    /// The end of a file as text, whatever is in it.
    private static func text(of file: URL) -> String { String(decoding: ((try? Data(contentsOf: file, options: .mappedIfSafe)) ?? Data()).suffix(1 << 16), as: UTF8.self) }

    /// Gives a new folder to work in, and takes it away again.
    private static func withFolder<Value>(_ work: (URL) async throws -> Value) async rethrows -> Value {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fcp-audio-master-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await work(folder)
    }

    // MARK: Running a tool

    /// What a tool learns of the helper's own surroundings. The folders, because many tools are scripts that need to find what
    /// they run on. Not the marks of a session of Claude Code, in case the helper was started out of one: the tool would take
    /// itself for a part of it.
    static func environment(for tool: URL, from own: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let signIn = ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
                      "CLAUDE_CODE_SKIP_BEDROCK_AUTH", "CLAUDE_CODE_SKIP_VERTEX_AUTH", "CLAUDE_CODE_SKIP_FOUNDRY_AUTH"]
        var environment = own.filter { !$0.key.hasPrefix("CLAUDE") || signIn.contains($0.key) }
        environment["PATH"] = ([tool.deletingLastPathComponent().path] + folders() + [own["PATH"] ?? ""]).filter { !$0.isEmpty }.joined(separator: ":")
        return environment
    }

    /// The time was up.
    private struct Late: Error {}

    /// Starts a tool and waits for it to end. Gives its exit status. It is stopped when the time is up, or with the task.
    private static func launch(_ tool: URL, _ arguments: [String], more: [String: String] = [:], in room: URL, input: URL?, output: URL, errors: URL, within seconds: Double) async throws -> Int32 {
        for file in [output, errors] { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let files = try input.map { [try FileHandle(forReadingFrom: $0)] } ?? [], outputs = try [output, errors].map { try FileHandle(forWritingTo: $0) }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = room
        process.environment = environment(for: tool).merging(more) { $1 }
        process.standardInput = files.first ?? FileHandle.nullDevice
        (process.standardOutput, process.standardError) = (outputs[0], outputs[1])
        let isLate = OSAllocatedUnfairLock(initialState: false)
        // The clock stands still while the Mac sleeps.
        let limit = Task {
            try await Task.sleep(for: .seconds(seconds), clock: .suspending)
            isLate.withLock { $0 = true }
            stop(process)
        }
        defer {
            limit.cancel()
            for file in files + outputs { try? file.close() }
        }
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch { process.terminationHandler = nil; continuation.resume(throwing: error); return }
                if Task.isCancelled || isLate.withLock({ $0 }) { stop(process) }
            }
        } onCancel: { stop(process) }
        try Task.checkCancellation()
        if isLate.withLock({ $0 }) { throw Late() }
        return status
    }

    /// Ends a tool and everything it has started, which is one group of processes. It gets three seconds, because Claude Code
    /// tidies up on its way out. After that it is over: one that does not listen would go on for good.
    private static func stop(_ process: Process) {
        let group = process.processIdentifier
        guard process.isRunning, group > 1 else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { kill(-group, SIGKILL) }
    }
}
