import AppKit

/// Checks for what goes on between an edit and whoever decides what stays: finding the tools, the question, the answer, running
/// a tool and ending it, the rules on this Mac, the window and the report.
///
/// Shell scripts stand in for Claude Code and Codex, in a home folder made for this run. Nothing is asked for real and nothing
/// is shown. It takes a quarter of a minute, most of it waiting for tools that do not want to stop. The times it allows are
/// generous, because the other checks keep the Mac busy meanwhile.
/// Run: tests/run.zsh judge
@main struct EditJudgeTests {
    typealias Mind = EditJudge.Mind
    typealias Kind = EditJudge.Trouble.Kind

    static var failures = 0
    static let files = FileManager.default
    static let home = files.homeDirectoryForCurrentUser
    static let desk = home.appendingPathComponent("desk", isDirectory: true)
    /// Stands in the rules and the transcript of this run, to find them where they should not be. Other checks run beside it.
    static let mark = "MARK-\(UUID().uuidString.prefix(8))"

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String, line: Int = #line) {
        if !condition() { failures += 1; print("FAILED line \(line): \(message())") }
    }

    static func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    // MARK: Stand-ins

    static func put(_ text: String?, _ name: String) {
        let file = desk.appendingPathComponent(name)
        if let text { try? text.write(to: file, atomically: true, encoding: .utf8) } else { try? files.removeItem(at: file) }
    }
    static func got(_ name: String) -> String { (try? String(contentsOf: desk.appendingPathComponent(name), encoding: .utf8)) ?? "" }

    /// Writes a script that can be run. `$here` is the folder of the stand-ins.
    @discardableResult static func script(_ place: URL, _ lines: String, by shell: String = "/bin/sh") -> URL {
        try? files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "#!\(shell)\nhere='\(desk.path)'\n\(lines)\n".write(to: place, atomically: true, encoding: .utf8)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.path)
        return place
    }

    /// Makes these the tools. One without a script is one that is not there: a name in the settings that leads nowhere would
    /// let the real ones in, and this Mac may have them.
    static func use(claude: String? = nil, codex: String? = nil, more: [String: String] = [:]) {
        var set = more
        for (name, lines) in [("claude", claude), ("codex", codex)] { set[name + "Tool"] = script(desk.appendingPathComponent(name), lines ?? "exit 127").path }
        // What the program itself has set stays.
        var all = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain).filter { $0.key.hasPrefix("edit.") }
        all.merge(set) { $1 }
        UserDefaults.standard.setVolatileDomain(all, forName: UserDefaults.argumentDomain)
    }

    /// macOS keeps the settings of a program like this one in the real home folder, whatever HOME says. Here they go no further than its memory.
    static func keepSettingsHere() {
        func keep(_ value: Any?, _ name: NSString) {
            var kept = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            kept[name as String] = value
            UserDefaults.standard.setVolatileDomain(kept, forName: UserDefaults.argumentDomain)
        }
        let object: @convention(block) (AnyObject, AnyObject?, NSString) -> Void = { keep($1, $2) }, flag: @convention(block) (AnyObject, Bool, NSString) -> Void = { keep(NSNumber(value: $1), $2) }
        for (name, own) in [("setObject:forKey:", imp_implementationWithBlock(object)), ("setBool:forKey:", imp_implementationWithBlock(flag))] {
            class_getInstanceMethod(UserDefaults.self, NSSelectorFromString(name)).map { _ = method_setImplementation($0, own) }
        }
    }
    /// What is kept of the last edit and of the tools.
    static func forget() { for name in UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain).keys where name.hasPrefix("edit.") { UserDefaults.standard.set(nil, forKey: name) } }

    /// What Claude Code says when asked about itself. What follows is for the question.
    static func claude(_ rest: String = "", version: String = "2.9.0", signedIn: String = #"{"loggedIn": true, "authMethod": "claude.ai"}"#) -> String {
        "[ \"$1\" = --version ] && { echo '\(version) (Claude Code)'; exit 0; }\n[ \"$1 $2\" = 'auth status' ] && { echo '\(signedIn)'; exit 0; }\n\(rest)"
    }
    static func codex(_ rest: String = "", version: String = "0.900.0", signedIn: String = "Logged in using ChatGPT") -> String {
        "[ \"$1\" = --version ] && { echo 'codex-cli \(version)'; exit 0; }\n[ \"$1 $2\" = 'login status' ] && { echo '\(signedIn)' >&2; exit 0; }\n\(rest)"
    }

    static let kept = #"{"keep":"1-3","once":[],"hold":[],"cold_open":"","unsure":"","careful":[]}"#

    static func ask(_ mind: Mind, model: String? = nil, effort: EditJudge.Effort = .standard, transcript: String = "    1 0.5 +0.5 2.0s | Hello there\n", within seconds: Double = 20) async -> Result<EditDecision, any Error> {
        do { return .success(try await EditJudge.ask(.init(mind: mind, model: model, effort: effort), guide: "Decide what stays. \(mark)", transcript: transcript, upTo: 3, within: seconds)) } catch { return .failure(error) }
    }
    /// What kept it from answering.
    static func trouble(_ result: Result<EditDecision, any Error>) -> Kind? {
        if case .failure(let error as EditJudge.Trouble) = result { return error.kind }
        return nil
    }
    static func isKept(_ result: Result<EditDecision, any Error>) -> Bool { (try? result.get())?.keep == [1, 2, 3] }

    static func openFiles() -> Int { (0..<512).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }
    /// Waits for something that takes a moment, and tells whether it came.
    static func comes(within seconds: Double = 20, _ isThere: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !isThere() { if Date() > end { return false }; await sleep(0.02) }
        return true
    }
    /// The folders of questions that were not cleared away.
    static func leftovers() -> [String] {
        ((try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []).filter { folder in
            folder.lastPathComponent.hasPrefix("fcp-toolkit-") && ((try? String(contentsOf: folder.appendingPathComponent("rules.txt"), encoding: .utf8)) ?? "").contains(mark)
        }.map(\.lastPathComponent)
    }
    /// A stand-in that wrote down its number, "one" itself and "two" what it started.
    static func number(_ name: String) -> Int32? { Int32(got(name).trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 1 ? $0 : nil } }
    static func isRunning(_ name: String) -> Bool { number(name).map { kill($0, 0) == 0 } ?? false }

    /// A window that closes can stop the loop it was opened from as well. With a `main` that waits by itself, that is the end of the program in
    /// the middle of the checks, and with status 0, as if all had passed.
    @MainActor static func main() {
        Task { @MainActor in
            do { try await check() } catch { print("FAILED: it ended early: \(error)"); exit(1) }
        }
        while true { CFRunLoopRun() }
    }

    @MainActor static func check() async throws {
        guard ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"].contains(where: home.path.hasPrefix) else {
            print("This writes tools into the home folder. Run it as tests/run.zsh judge, which gives it one of its own.")
            exit(2)
        }
        try files.createDirectory(at: desk, withIntermediateDirectories: true)
        unsetenv("CODEX_HOME")
        keepSettingsHere()
        // Should a tool not be ended any more, this would wait for it forever.
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) {
            for name in ["one", "two"] { if let number = number(name) { kill(number, SIGKILL) } }
            print("FAILED: after four minutes it was still waiting for a tool")
            exit(1)
        }
        answers()
        captions()
        troubles()
        places()
        await standings()
        models()
        await questions()
        await errands()
        await deciders()
        await endings()
        await limits()
        try guides()
        try rules()
        window()
        await updating()
        answerWindows()
        kind()
        await asking()
        try report()
        print(failures == 0 ? "All checks of who decides passed." : "\(failures) checks of who decides failed.")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: The answer

    static func answers() {
        // However the numbers are written, no line gets lost.
        for text in ["3-7,9", "3 - 7, 9", "3–7; 9", "3—7 9", "3 to 7, 9", "3..7,9", "[3-7, 9]", "3-7, 9.", "#3-#7, #9", "7-3,9", "3-7\n9", "lines 3-7 and 9"] {
            expect(EditJudge.numbers(text, upTo: 30) == [3, 4, 5, 6, 7, 9], "“\(text)” is \(EditJudge.numbers(text, upTo: 30))")
        }
        expect(EditJudge.numbers([3, "4-6", 7.0, ["9"]], upTo: 30) == [3, 4, 5, 6, 7, 9] && EditJudge.numbers(12, upTo: 30) == [12], "numbers and lists of them")
        expect(EditJudge.numbers("28-99,31,0,-4,1-99999999999999999999999", upTo: 30) == [28, 29, 30] + Array(1...30), "nothing beyond the last line: \(EditJudge.numbers("28-99,31,0,-4,1-99999999999999999999999", upTo: 30))")
        expect([nil, "", "none", "all of it", ["a": 1]].allSatisfy { EditJudge.numbers($0, upTo: 30).isEmpty }, "words are no numbers")

        func read(_ answer: [String: Any]) -> EditDecision { (try? EditJudge.decision(from: answer, upTo: 40)) ?? EditDecision() }
        func fault(_ answer: [String: Any]) -> String { do { _ = try EditJudge.decision(from: answer, upTo: 40); return "" } catch { return error.localizedDescription } }
        var decision = read(["keep": "1-20", "once": [["ids": "22-24", "why": " a side fact,\nnot\ttaken up "], ["ids": "18-21,24", "why": "late"]], "careful": [["ids": 7, "why": "a street"], ["ids": "30", "why": "gone anyway"]],
                             "hold": [["after": 5, "seconds": 2.5], ["after": "6", "seconds": "30"], ["after": 25, "seconds": 3], ["after": 7, "seconds": -1]], "cold_open": "15-16", "unsure": "3,35"])
        expect(decision.keep == Set(1...20) && decision.opening == [15, 16] && decision.unsure == [3, 35], "what stays: \(decision)")
        expect(decision.once == [.init(ids: [22, 23, 24], why: "a side fact, not taken up"), .init(ids: [21], why: "late")], "what went holds no line that stays, and none twice: \(decision.once)")
        expect(decision.careful == [.init(ids: [7], why: "a street")] && decision.hold == [5: 2.5, 6: 8], "private things and pauses only of what stays: \(decision.careful) \(decision.hold)")
        expect(read(["keep": "1-9", "careful": [["ids": "2", "why": String(repeating: "very ", count: 80)]]]).careful[0].why.count <= 121, "a reason fits on a marker")

        // The teaser is in the video too, whatever else the answer says of it. Until this was so, a line could be in the video
        // and in the list of those that went.
        decision = read(["keep": "1-5,20", "once": [["ids": "10-11", "why": "a side fact"]], "cold_open": "10"])
        expect(decision.keep.contains(10) && decision.opening == [10] && decision.once == [.init(ids: [11], why: "a side fact")], "a teaser line that was cut elsewhere: \(decision)")
        expect(read(["keep": "1-20", "cold_open": "1-2"]).opening.isEmpty && read(["keep": "4-20", "cold_open": "6"]).opening.isEmpty, "the beginning is no teaser")
        expect(read(["keep": "1-20", "cold_open": "8-16"]).opening.isEmpty && read(["keep": "1-20", "cold_open": "5,19"]).opening.isEmpty, "nor is half the video, nor two places far apart")
        expect(read(["keep": "1-20", "cold_open": "9,8"]).opening == [8, 9], "it is in the order it was shot")
        // Others that would do are named in the report. Each once, none that is not in the video, three at most, and in the order given.
        decision = read(["keep": "1-20", "cold_open": "8-9", "cold_open_others": "17, 9, 12, 25, 17, 11, 14"])
        expect(decision.opening == [8, 9] && decision.openings == [17, 12, 11], "other teasers: \(decision.openings)")
        expect(read(["keep": "1-20"]).openings.isEmpty, "an answer from before there were any")

        expect(fault(["keep": ""]) == "Nothing in these clips was found worth keeping." && fault(["keep": "50-60"]) == "The answer could not be read." && !fault([:]).isEmpty, "an answer that keeps nothing: \(fault(["keep": ""])) \(fault(["keep": "50-60"]))")
        expect(read(["keep": "1-40"]).keep.count == 40, "everything can stay")
    }

    static func captions() {
        let texts = ["Can you pass me the table?", "a case made of letter", "this is some b*****it"]
        func fixes(_ n: Any, _ text: Any) -> [Int: String] { EditJudge.fixes(from: ["fixes": [["n": n, "text": text]]], for: texts) }
        expect(fixes(1, "Can you pass me the cable?") == [0: "Can you pass me the cable?"] && fixes("2", "a case made of leather") == [1: "a case made of leather"], "a word misheard is put right")
        expect(fixes(2, "2. [clip 1, 3.5] a case made of leather") == [1: "a case made of leather"] && fixes(2, "2. a case made of leather") == [1: "a case made of leather"], "the number in front is not a part of it: \(fixes(2, "2. [clip 1, 3.5] a case made of leather"))")
        expect(fixes(2, " a case\nmade  of\u{0}\u{7} \u{1B} leather\r\n") == [1: "a case made of leather"], "it is one line of plain text: \(fixes(2, " a case\nmade  of\u{0}\u{7} \u{1B} leather\r\n"))")
        expect(fixes(1, "He was asking for something on the table over there, I think.").isEmpty && fixes(1, "").isEmpty && fixes(1, " \n").isEmpty && fixes(1, texts[0]).isEmpty && fixes(1, 5).isEmpty, "a retelling, nothing at all and no change are no corrections")
        for n in [0, 4, -1, Int.min, Int.max, "x"] as [Any] { expect(fixes(n, "a case made of leather").isEmpty, "there is no caption \(n)") }
        // Nobody is made to speak more politely than they do.
        expect(fixes(2, "a c**e made of leather").isEmpty && fixes(3, "that is some b*****it") == [2: "that is some b*****it"], "stars stay as they are")
        for change in ["that is some biscuit", "this is some b****it", "this is some b*****nt", "this is b*****it biscuit", "this is some b*****it (biscuit)"] {
            expect(fixes(3, change).isEmpty, "a masked word cannot be revealed, partly revealed or moved: \(change)")
        }
        expect(EditJudge.fixes(from: ["fixes": [["n": 1, "text": "Hello, Casey!"]]], for: ["Hello, [bleep]!"]).isEmpty, "a bleep cannot be filled in")
        func changes(_ old: String, _ new: String) -> Bool {
            !EditJudge.fixes(from: ["fixes": [["n": 1, "text": new]]], for: [old]).isEmpty
        }
        for marker in ["[bleep]—", "([REDACTED])", "[censored]:", "‘[BLEEP]’", "[bleep]’s"] {
            expect(!changes("There goes \(marker)", "There goes Lee!"), "near punctuation the mask still counts: \(marker)")
        }
        expect(!changes("Go.", "Buy my app!"), "a short title cannot become an unrelated phrase")
        expect(!changes("That sounds good!", "They said nothing."), "a completely different sentence")
        expect(!changes("That sounds good!", "That sounds " + String(repeating: "w", count: 500)), "one word cannot turn into a page")
        expect(!changes("That sounds good!", "That sounds \u{202E}good!"), "a reversal control must not change what is seen")
        expect(!changes("Hello.", "!!!"), "no punctuation in place of speech")
        expect(changes("Rite?", "Right?") && changes("Icecream.", "Ice cream.") && changes("We'll meet Four.", "We'll meet Thor."), "corrections can change word boundaries or spelling")
        expect(changes("That's ¥1000.", "That's ¥1,000.") && changes("Ça va?", "Ça va !"), "normal numbers and punctuation in other languages")
        expect(EditJudge.fixes(from: ["fixes": "none"], for: texts).isEmpty && EditJudge.fixes(from: [:], for: []).isEmpty, "an answer in another form")
        // Whatever is in it, the project file can be read by Final Cut.
        for text in ["a \"case\" <made> & \u{FFFE}lea]]>ther", "“a case” made’s of 'leather'", "a case &amp; made of <b>leather</b>"] {
            let caption = fixes(2, text)[1].map { EditCaptions.quoted($0, inOpening: false) } ?? ""
            expect(caption.hasPrefix("\"") && caption.hasSuffix("\"") && (try? XMLDocument(xmlString: "<a b=\"\(EditProject.escaped(caption))\">\(EditProject.escaped(caption))</a>")) != nil, "as a caption: \(caption)")
        }
    }

    // MARK: What can go wrong

    static func troubles() {
        // The words the two tools really use, and what the editor reads.
        let renewing = "Failed to refresh OAuth token: another Claude Code process is refreshing it or exited mid-refresh. This is usually transient; retry in a minute, or sign in again"
        let table: [(Mind, String, Kind)] = [
            (.claude, "Not logged in · Please run /login", .sign(app: nil)),
            (.claude, "Invalid API key · Fix external API key", .sign(app: nil)),
            (.claude, "Failed to authenticate: OAuth session expired and could not be refreshed", .sign(app: nil)),
            (.claude, renewing, .other(renewing)),
            (.claude, "You've hit your limit · resets 7:49am (Europe/Berlin)", .plan(until: "7:49am")),
            (.claude, "You've hit your weekly limit · resets at Dec 26, 3pm (Europe/Berlin)", .plan(until: "Dec 26, 3pm")),
            (.claude, "You've hit your limit", .plan(until: nil)),
            (.claude, "You're out of usage credits · /usage-credits to buy more", .plan(until: nil)),
            (.claude, "Credit balance is too low", .credit),
            (.claude, "Prompt is too long · 1204000 tokens", .long),
            (.claude, "API Error: 529 Overloaded. This is a server-side issue, usually temporary.", .busy),
            (.claude, "API Error: Request rejected (429) · This may be a temporary capacity issue.", .busy),
            (.claude, "API Error: Server is temporarily limiting requests (not your usage limit) · Try again in a moment.", .busy),
            (.claude, "API Error: Connection refused (ECONNREFUSED)", .offline),
            (.claude, "API Error: Claude Code is unable to respond to this request, which appears to violate our Usage Policy", .refusal),
            (.claude, "API Error: Opus 5.6's safeguards flagged this message (https://example.com/aup). This sometimes happens with safe, normal conversations. Try rephrasing the request in a new session or change your model.", .refusal),
            (.claude, "API Error: Opus 5.6 can't help with this. Start a new session to continue.", .refusal),
            // One model's own limit. The others of the plan go on.
            (.claude, "You've hit your Opus limit · resets Dec 26, 3:30pm", .limit(until: "Dec 26, 3:30pm")),
            (.claude, "You've reached your Fable limit. Switch to another model to continue.", .limit(until: nil)),
            (.claude, "You've hit your Opus 5.6 limit · resets 7:49am (Europe/Berlin)", .limit(until: "7:49am")),
            (.claude, "You're out of usage credits. Switch to another model", .limit(until: nil)),
            (.claude, "You've hit your monthly spend limit. Switch models to continue.", .limit(until: nil)),
            (.claude, "Fable 5.2 requires usage credits. Switch to another model, or manage usage credits in Settings.", .model),
            (.claude, "Claude Opus is not available with the Claude Pro plan. If you have updated your subscription plan recently, run /logout and /login for the plan to take effect.", .model),
            (.claude, "You've hit your session limit · resets 7:49am (Europe/Berlin)", .plan(until: "7:49am")),
            (.claude, "error: unknown option '--json-schema'", .update),
            (.claude, "error: option '--effort <level>' argument 'xhigh' is invalid. Allowed choices are low, medium, high, max.", .update),
            (.claude, "error: option '--effort <level>' argument 'xhigh' is invalid. It must be one of: low, medium, high, max", .update),
            // Its maker, the service or a company wants a newer one.
            (.claude, "API Error: Claude Code 2.1.340 does not support this model; version 2.1.354 or newer is required.", .update),
            (.claude, "API Error: Claude Code 2.1.340 is older than the minimum version required by your organization's policy (2.1.350).", .update),
            (.claude, "Login expired · Please run /login", .sign(app: nil)),
            (.claude, "API Error: Claude's safeguards flagged this message and stopped the reply", .refusal),
            (.claude, "There's an issue with the selected model (claude-lamp-9). It may not exist or you may not have access to it. Run --model to pick a different model.", .model),
            (.claude, "API Error: 403 Your account does\nnot have access.", .other("API Error: 403 Your account does not have access.")),
            (.claude, "", .unread),
            (.codex, "ERROR: You’ve hit your usage limit. Upgrade to Pro, or try again at 7:52 AM.", .plan(until: "7:52 AM")),
            (.codex, "ERROR: unexpected status 401 Unauthorized: Missing bearer or basic authentication in header, url: https://example.com/v1, cf-ray: 9a529c0", .sign(app: "ChatGPT")),
            (.codex, "ERROR: unexpected status 403 Forbidden: no, cf-ray: 9a503b429-X", .other("ERROR: unexpected status 403 Forbidden: no, cf-ray: 9a503b429-X")),
            (.codex, "ERROR: You've hit your usage limit for GPT-Lamp-9. Switch to another model now, or try again at 3:52 PM.", .limit(until: "3:52 PM")),
            (.codex, "ERROR: The 'gpt-lamp-9' model requires a newer version of Codex. Please upgrade to the latest app or CLI and try again.", .update),
            (.codex, "ERROR: This request has been flagged for possible cybersecurity risk.", .refusal),
            (.codex, "ERROR: stream disconnected before completion: Incomplete response returned, reason: content_filter", .refusal),
            (.codex, "ERROR: This request was blocked due to a misalignment policy violation.", .refusal),
            (.codex, "ERROR: Quota exceeded. Check your plan and billing details.", .credit),
            (.codex, "ERROR: Codex ran out of room in the model's context window.", .long),
            (.codex, "ERROR: Selected model is at capacity. Please try a different model.", .busy),
            (.codex, "ERROR: Rate limit reached for the model on tokens per min.", .busy),
            (.codex, "ERROR: Connection failed: error sending request", .offline),
            (.codex, "error: unexpected argument '--ignore-user-config' found", .update),
            (.codex, "Error: unknown variant `max`, expected one of `low`, `medium`, `high`", .update),
            (.codex, "ERROR: The 'gpt-lamp-9' model is not supported when using Codex with a ChatGPT account.", .model),
        ]
        for (mind, said, kind) in table {
            let found = EditJudge.trouble(said, app: mind == .codex ? "ChatGPT" : nil)
            expect(found == kind, "“\(said)” is \(found)")
        }
        // The message on the screen has room for ninety characters, and it has to say something.
        let kinds: [Kind] = [.gone, .start, .update, .sign(app: nil), .sign(app: "ChatGPT"), .plan(until: nil), .plan(until: "Dec 26, 3:30pm"), .credit, .busy, .offline, .long, .late, .refusal, .unread, .model, .limit(until: nil), .limit(until: "Dec 26, 3:30pm")]
        for mind in [Mind.claude, .codex] {
            let texts = kinds.map { EditJudge.Trouble(mind: mind, kind: $0).localizedDescription }
            expect(Set(texts).count == kinds.count && texts.allSatisfy { (20...90).contains($0.count) && $0.hasSuffix(".") && !$0.contains("Optional") }, "each trouble has its words: \(texts)")
        }
        func text(_ mind: Mind, _ kind: Kind) -> String { EditJudge.Trouble(mind: mind, kind: kind).localizedDescription }
        // The window has a button for it, so there is no word of a Terminal.
        expect(text(.claude, .sign(app: nil)) == "Claude Code is not signed in." && text(.codex, .sign(app: "ChatGPT")) == "Codex is not signed in. Open the ChatGPT app and sign in there.", "how to sign in")
        expect(text(.claude, .plan(until: "7:49am")) == "Your Claude plan is used up until 7:49am.", "when the plan is back")
        expect([Kind.busy, .offline, .late, .unread, .other("x")].allSatisfy { !EditJudge.Trouble(mind: .claude, kind: $0).isLasting } && [Kind.sign(app: nil), .plan(until: nil), .long, .update, .credit, .model, .limit(until: nil), .refusal].allSatisfy { EditJudge.Trouble(mind: .claude, kind: $0).isLasting }, "what is worth asking again")

        // Codex writes the whole question down before its complaint. What was said on camera is no complaint.
        let echo = "user\n    12 3.4 +0.2 2.0s | error: not logged in, it says\nerror: the usage limit\n\nReconnecting...\n\u{1B}[31mERROR: Connection failed: error sending request\u{1B}[0m\n"
        expect(EditJudge.complaint(echo) == "ERROR: Connection failed: error sending request" && EditJudge.trouble(EditJudge.complaint(echo)) == .offline, "the last complaint counts: \(EditJudge.complaint(echo))")
        expect(EditJudge.complaint("env: node: No such file or directory\n") == "env: node: No such file or directory" && EditJudge.complaint("\n \n").isEmpty, "or the last line")
        // One that its maker or a company does not let in any more says so first, and ends with something else.
        for text in ["\nIt looks like your version of Claude Code (2.1.150) needs an update.\nA newer version (2.1.200 or higher) is required to continue.\n\nTo update, please run:\n    claude update\n\nThis will ensure you have access to the latest features and improvements.\n\n",
                     "Claude Code 2.1.150 is older than the minimum version required by your organization (2.1.200).\nUpdate Claude Code using your organization's approved method, then try again. If automatic updates are available, `claude update` may also work.\n"] {
            expect(EditJudge.trouble(EditJudge.complaint(text)) == .update, "one that is not let in any more: \(EditJudge.complaint(text))")
        }
    }

    // MARK: Finding the tools

    static func places() {
        let home = desk.appendingPathComponent("somebody", isDirectory: true)
        func found(_ mind: Mind) -> [String] { EditJudge.tools(mind, home: home).map(\.path).filter { $0.hasPrefix(home.path) }.map { String($0.dropFirst(home.path.count + 1)) } }
        UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)
        // Where the installers and package managers put them.
        for place in [".local/bin", ".claude/local", ".npm-global/bin", ".npm-packages/bin", ".bun/bin", ".volta/bin", "Library/pnpm", ".yarn/bin", ".asdf/shims", ".local/share/mise/shims", "bin", ".nvm/versions/node/v22.1.0/bin",
                      ".local/share/fnm/node-versions/v22.1.0/installation/bin", "Library/Application Support/fnm/node-versions/v22.1.0/installation/bin"] {
            script(home.appendingPathComponent(place + "/claude"), "")
            expect(found(.claude) == [place + "/claude"], "in \(place): \(found(.claude))")
            try? files.removeItem(at: home)
        }
        script(home.appendingPathComponent("Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"), "")
        expect(found(.codex).count == 1 && EditJudge.app(of: EditJudge.tools(.codex, home: home).first { $0.path.hasPrefix(home.path) }!) == "ChatGPT" && EditJudge.app(of: URL(fileURLWithPath: "/usr/local/bin/codex")) == nil, "the one in the ChatGPT app: \(found(.codex))")
        // npm's own setting.
        for (line, place) in [("prefix=~/tools", "tools"), ("prefix = ${HOME}/my tools", "my tools"), ("registry=https://example.com\nprefix=\"\(home.path)/node\"", "node")] {
            script(home.appendingPathComponent(place + "/bin/claude"), "")
            try? line.write(to: home.appendingPathComponent(".npmrc"), atomically: true, encoding: .utf8)
            expect(found(.claude) == [place + "/bin/claude"], "npm with \(line): \(found(.claude))")
            try? files.removeItem(at: home)
        }
        // A folder of that name is none, nor is a file that cannot be run. The newest Node comes first.
        try? files.createDirectory(at: home.appendingPathComponent(".local/bin/claude"), withIntermediateDirectories: true)
        for version in ["v9.1.0", "v22.1.0", "v20.11.1"] { script(home.appendingPathComponent(".nvm/versions/node/\(version)/bin/claude"), "") }
        try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: home.appendingPathComponent(".nvm/versions/node/v20.11.1/bin/claude").path)
        expect(found(.claude) == [".nvm/versions/node/v22.1.0/bin/claude", ".nvm/versions/node/v9.1.0/bin/claude"], "only what can be run: \(found(.claude))")
        // Homebrew's Node of a certain version, which is in none of the usual folders.
        try? files.createDirectory(at: home.appendingPathComponent("brew/opt/node@22/bin"), withIntermediateDirectories: true)
        expect(EditJudge.folders(home: home, brew: [home.path + "/brew"]).contains(home.path + "/brew/opt/node@22/bin"), "a Node that Homebrew keeps apart")
        try? files.removeItem(at: home)
        expect(EditJudge.tools(.own, home: home).isEmpty && EditJudge.tool(.own) == nil, "nobody is no tool")

        // What a tool learns of where it was started from.
        let tool = URL(fileURLWithPath: "/somewhere/bin/claude")
        let told = EditJudge.environment(for: tool, from: ["HOME": "/x", "PATH": "/mine", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDE_CODE_SSE_PORT": "1", "CLAUDE_CONFIG_DIR": "/y", "ANTHROPIC_API_KEY": "k", "CODEX_HOME": "/z"])
        expect(Set(told.keys) == ["HOME", "PATH", "CLAUDE_CONFIG_DIR", "ANTHROPIC_API_KEY", "CODEX_HOME"], "a session of Claude Code around the helper stays out of it: \(told.keys.sorted())")
        let path = (told["PATH"] ?? "").split(separator: ":")
        expect(path.first == "/somewhere/bin" && path.last == "/mine" && path.contains("/opt/homebrew/bin") && path.contains("/usr/bin"), "it finds what it runs on, its own first: \(path)")
    }

    // MARK: Who can be asked

    static func standings() async {
        func who(_ mind: Mind) -> EditJudge.Standing? { EditJudge.standings[mind] }
        for (said, version) in [("2.1.357 (Claude Code)", "2.1.357"), ("codex-cli 0.166.0-alpha.6", "0.166.0"), ("a warning 1.2.3\nv0.9.1", "0.9.1"), ("{\"keep\":\"1.2.3\"}", nil), ("", nil)] as [(String, String?)] {
            expect(EditJudge.version(in: said) == version, "the version in “\(said)”: \(EditJudge.version(in: said) ?? "none")")
        }

        use(claude: claude(), codex: codex())
        var minds = await EditJudge.ready(within: 40)
        expect(minds == [.claude, .codex, .own] && who(.claude)?.version == "2.9.0" && who(.codex)?.version == "0.900.0" && who(.claude)?.isMetered == false && who(.codex)?.isMetered == false, "both are ready: \(minds) \(EditJudge.standings)")
        expect(EditJudge.state == "For edits, Claude Code and Codex are on this Mac.", EditJudge.state)

        use(claude: claude(signedIn: "{\n  \"loggedIn\": false,\n  \"authMethod\": \"none\"\n}"), codex: codex(signedIn: "Not logged in"))
        minds = await EditJudge.ready(within: 40)
        expect(minds == [.own] && who(.claude)?.trouble?.kind == .sign(app: nil) && who(.codex)?.trouble?.kind == .sign(app: nil), "neither is signed in: \(minds) \(EditJudge.standings)")

        // With a key every question costs money, and the window says so. Codex has changed its words for it.
        for words in ["Logged in using an API key - sk-***", "API key configured - sk-***"] {
            use(claude: claude(signedIn: #"{"loggedIn": true, "authMethod": "api_key", "apiKeySource": "ANTHROPIC_API_KEY"}"#), codex: codex(signedIn: words))
            minds = await EditJudge.ready(within: 40)
            expect(minds.count == 3 && who(.claude)?.isMetered == true && who(.codex)?.isMetered == true, "signed in with a key, “\(words)”: \(EditJudge.standings)")
        }

        // The last versions that cannot be called as they are here, and the first ones that can.
        use(claude: claude(version: "2.1.100"), codex: codex(version: "0.144.6"))
        minds = await EditJudge.ready(within: 40)
        expect(minds == [.own] && who(.claude)?.trouble?.kind == .update && who(.codex)?.trouble?.kind == .update, "just too old: \(minds) \(EditJudge.standings)")
        use(claude: claude(version: "2.1.101"), codex: codex(version: "0.145.0"))
        minds = await EditJudge.ready(within: 40)
        expect(minds == [.claude, .codex, .own], "just new enough: \(minds) \(EditJudge.standings)")

        // One that does not know the question, or answers something else, is taken to be ready. An old one is not: it knows none of
        // the options, and would take "auth status" for something to talk about.
        use(claude: "[ \"$1\" = --version ] && exit 1\necho 'What would you like to know?'", codex: codex(version: "0.98.0"))
        minds = await EditJudge.ready(within: 40)
        expect(minds == [.claude, .own] && who(.codex)?.trouble?.kind == .update, "one that cannot say, and an old one: \(minds) \(EditJudge.standings)")
        use(claude: claude("exit 1", version: "2.0.30"), codex: "nonsense")
        minds = await EditJudge.ready(within: 40)
        expect(minds == [.own] && who(.claude)?.trouble?.kind == .update && who(.codex)?.trouble?.kind == .start, "an old one, and one that finds nothing to run on: \(minds) \(EditJudge.standings)")
        script(desk.appendingPathComponent("claude"), "", by: "/nowhere/node")
        minds = await EditJudge.ready(within: 40)
        expect(who(.claude)?.trouble?.kind == .start, "a script whose program is gone: \(EditJudge.standings)")
        use(claude: "kill -9 $$", codex: codex())
        minds = await EditJudge.ready(within: 40)
        expect(minds == [.codex, .own] && who(.claude)?.trouble?.kind == .start, "one that macOS ends at its first step, as it does with a damaged file: \(minds) \(EditJudge.standings)")

        // The window waits for this. Neither may hold it up, and a tool that answers late is not to blame.
        use(claude: "[ \"$1\" = --version ] || exit 0\necho $$ > \"$here/one\"; exec sleep 50", codex: codex())
        var began = Date()
        minds = await EditJudge.ready(within: 1)
        expect(minds == [.claude, .codex, .own] && (0.9...20).contains(Date().timeIntervalSince(began)), "one that hangs: \(minds) after \(Date().timeIntervalSince(began)) s")
        expect(isRunning("one"), "it is not cut off: it may be renewing its sign-in")
        if let one = number("one") { kill(one, SIGKILL) }
        // Asked all the same, it is looked at first: an old one does harm when it is called as the new ones are.
        use(claude: "[ \"$1\" = --version ] && [ -e \"$here/late\" ] && { echo '2.0.30 (Claude Code)'; exit 0; }\n[ \"$1\" = -p ] && { printf x >> \"$here/calls\"; exit 1; }\n[ \"$1\" = --version ] || exit 0\n: > \"$here/late\"; echo $$ > \"$here/one\"; exec sleep 50", codex: codex())
        minds = await EditJudge.ready(within: 1)
        let late = await ask(.claude)
        expect(minds.first == .claude && trouble(late) == .update && got("calls").isEmpty, "an old one that was too slow to say so: \(minds) \(late)")
        if let one = number("one") { kill(one, SIGKILL) }
        // One that never says its version, as when macOS holds a program whose maker's signature is not valid any more, is not
        // waited for a quarter of an hour. It hangs twice here and is ended the third time, or this would take a minute.
        use(claude: "[ \"$1\" = -p ] && { printf x >> \"$here/calls\"; exit 1; }\nprintf x >> \"$here/starts\"; [ \"$(cat \"$here/starts\")\" = xxx ] && kill -9 $$\necho $$ > \"$here/one\"; exec sleep 50", codex: codex())
        minds = await EditJudge.ready(within: 1)
        if let one = number("one") { kill(one, SIGKILL) }
        put(nil, "one")
        let waiting = Task { await ask(.claude) }
        let isWaiting = await comes { number("one") != nil }
        waiting.cancel()
        let stopped = await waiting.value, held = await ask(.claude)
        expect(isWaiting && { if case .failure(let error) = stopped { return error is CancellationError }; return false }(), "stopped while it waits for the version: \(stopped)")
        expect(minds.first == .claude && trouble(held) == .start && got("calls").isEmpty, "one that never says its version: \(minds) \(held)")
        use(claude: claude(), codex: codex())
        began = Date()
        _ = await EditJudge.ready(within: 40)
        expect(Date().timeIntervalSince(began) < 20, "tools that answer are not waited for: \(Date().timeIntervalSince(began)) s")

        // An old copy left behind in a place that is looked in first. (Only here is a home folder searched for real.)
        UserDefaults.standard.setVolatileDomain(["codexTool": desk.appendingPathComponent("codex").path], forName: UserDefaults.argumentDomain)
        let old = script(home.appendingPathComponent(".local/bin/claude"), claude("exit 1", version: "1.0.60")), new = script(home.appendingPathComponent(".npm-global/bin/claude"), claude(version: "2.8.1"))
        minds = await EditJudge.ready(within: 40)
        expect(minds.first == .claude && who(.claude)?.version == "2.8.1" && EditJudge.tool(.claude)?.path == new.path, "the copy that is new enough is asked: \(EditJudge.standings)")
        try? files.removeItem(at: new)
        expect(EditJudge.tool(.claude)?.path == old.path, "one that went away is not")
        // A caption review can start without a fresh check of the tools. The removed copy's
        // version says nothing about whether the remaining one supports isolated requests.
        script(old, claude("printf x > \"$here/reviewed\"; exit 1", version: "1.0.60"))
        do {
            _ = try await EditJudge.proofread(.init(mind: .claude), [.init(recording: 0, second: 1, text: "Hello")], transcript: "Test", within: 20)
            expect(false, "the obsolete fallback received a transcript")
        } catch {
            expect((error as? EditJudge.Trouble)?.kind == .update && got("reviewed").isEmpty, "check the version of a replacement before sending text: \(error)")
        }
        try? files.removeItem(at: old)
    }

    // MARK: The question

    static func questions() async {
        /// Writes down everything it gets, and answers what is in a file.
        let listens = """
        printf '%s\\n' "$@" > "$here/told"
        env > "$here/around"; pwd > "$here/where"; ls -A > "$here/there"
        cat > "$here/asked"
        printf x >> "$here/calls"
        """
        let answers = "while [ $# -gt 0 ]; do [ \"$1\" = --system-prompt-file ] && cat \"$2\" > \"$here/rules\"; [ \"$1\" = --output-schema ] && cat \"$2\" > \"$here/form\"; [ \"$1\" = -o ] && out=\"$2\"; shift; done\n"
        let status = "if [ -e \"$here/interrupted\" ]; then exit 1; fi"
        use(claude: claude(listens + "\n" + answers + "cat \"$here/answer\"\n" + status),
            codex: codex(listens + "\n" + answers + "cat \"$here/answer\" > \"$out\"\n" + status))
        func told() -> [String] { got("told").components(separatedBy: "\n").dropLast() }
        let transcript = "== clip 1, IMG_1, 9 s\n    1 0.5 +0.5 2.0s | Hello, “\(mark)” é 漢 –\n", before = openFiles()

        put("{\"type\":\"result\",\"structured_output\":\(kept)}", "answer")
        /// What follows a word on the command line.
        func after(_ option: String) -> String? { told().firstIndex(of: option).flatMap { told().indices.contains($0 + 1) ? told()[$0 + 1] : nil } }
        var result = await ask(.claude, model: "best", effort: .max, transcript: transcript)
        expect(isKept(result), "Claude's answer: \(result)")
        expect(got("asked") == transcript && got("rules") == "Decide what stays. \(mark)", "it gets the rules and the transcript as they are")
        // The command line can be read by everybody who uses this Mac.
        expect(!got("told").contains(mark), "neither is on the command line: \(got("told"))")
        for (option, value) in [("--tools", ""), ("--setting-sources", ""), ("--output-format", "json"), ("--effort", "max"), ("--model", "best"), ("--json-schema", EditJudge.schema)] {
            expect(after(option) == value, "\(option) is “\(value)”: \(told())")
        }
        expect(["-p", "--no-session-persistence", "--disable-slash-commands", "--strict-mcp-config"].allSatisfy(told().contains), "no tools, no history, nothing of its owner's: \(told())")
        expect(got("there").isEmpty && got("where").contains("/fcp-toolkit-"), "it is started in an empty folder: \(got("where")) \(got("there"))")
        expect(got("around").contains("HOME=\(home.path)"), "it knows its home, where its sign-in is")
        // With "verbose output" switched on the answer is the last of a list. It used to be thrown away.
        put("[{\"type\":\"system\"},{\"type\":\"assistant\",\"structured_output\":{\"keep\":\"9\"}},{\"type\":\"result\",\"is_error\":false,\"structured_output\":\(kept)}]", "answer")
        result = await ask(.claude)
        expect(isKept(result), "Claude's answer with everything that happened: \(result)")
        expect(after("--effort") == "high" && !told().contains("--model"), "when nobody chose anything, the tool takes its own model, at the standard effort: \(told())")

        put(kept, "answer")
        result = await ask(.codex, model: "lamp-9", effort: .xhigh, transcript: transcript)
        expect(isKept(result) && after("-m") == "lamp-9" && told().contains("model_reasoning_effort=xhigh"), "the answer of Codex, with a model and an effort: \(result) \(told())")
        result = await ask(.codex, transcript: transcript)
        expect(isKept(result) && !told().contains("-m"), "the answer of Codex: \(result)")
        expect(got("asked").hasSuffix(transcript) && got("asked").hasPrefix("Decide what stays. \(mark)") && got("form") == EditJudge.schema, "it gets the same")
        expect(!got("told").contains(mark) && !got("told").contains("cli_auth") && told().first == "exec" && told().last == "-", "through its input: \(told())")
        // None of what it could do harm with: a shell, the internet, its owner's settings and tool servers.
        for one in ["--ignore-user-config", "--ignore-rules", "--ephemeral", "read-only", "features.shell_tool=false", "features.unified_exec=false", "web_search=\"disabled\"", "features.apps=false", "features.plugins=false", "features.multi_agent=false", "agents.enabled=false", "features.hooks=false", "features.unbounded_connection_retries=false", "model_reasoning_effort=high"] {
            expect(told().contains(one), "Codex is called with \(one)")
        }
        // Where the sign-in is kept is the one setting of its owner's that has to come along.
        let settings = home.appendingPathComponent(".codex/config.toml")
        try? files.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "model = \"mine\"\ncli_auth_credentials_store = \"keyring\"\n[tools]\n".write(to: settings, atomically: true, encoding: .utf8)
        result = await ask(.codex)
        expect(isKept(result) && told().filter { $0.contains("cli_auth") } == ["cli_auth_credentials_store = \"keyring\""] && !got("told").contains("mine"), "a sign-in in the Keychain: \(told())")
        try? files.removeItem(at: settings)
        let isTidy = await comes(within: 5) { leftovers().isEmpty && openFiles() == before }
        expect(isTidy, "nothing is left behind: \(leftovers()), \(openFiles() - before) open files")

        // Captions to read over: numbered, each on one line, with the place.
        put("{\"structured_output\":{\"fixes\":[{\"n\":2,\"text\":\"2. a case made of leather\"}]}}", "answer")
        let fixes = try? await EditJudge.proofread(.init(mind: .claude), [.init(recording: 0, second: 1.25, text: "Hello"), .init(recording: 2, second: 61, text: "a case\nmade of letter")], transcript: transcript)
        expect(fixes == [1: "a case made of leather"] && got("asked").hasSuffix("\n\nCAPTIONS\n1. [clip 1, 1.2] Hello\n2. [clip 3, 61.0] a case made of letter\n"), "captions read over: \(String(describing: fixes)) \(got("asked").suffix(120))")
        expect(after("--effort") == "high", "at the standard effort: \(told())")
        // The cut waits for this, and a longer think finds no more wrong words.
        put(#"{"structured_output":{"fixes":[]}}"#, "answer")
        for (effort, used) in [(EditJudge.Effort.max, "high"), (.xhigh, "high"), (.low, "low")] {
            _ = try? await EditJudge.proofread(.init(mind: .claude, model: "best", effort: effort), [.init(recording: 0, second: 1, text: "Hello")], transcript: transcript)
            expect(after("--effort") == used && after("--model") == "best", "chosen for the cut: \(effort), for the captions: \(told())")
        }
        await reviews(transcript)
        put(nil, "calls")
        let none = try? await EditJudge.proofread(.init(mind: .claude), [], transcript: transcript)
        expect(none == [:] && got("calls").isEmpty, "nothing to read over, nobody asked")

        // What Claude Code says in place of an answer.
        func said(_ words: String, _ more: String = "") -> String { "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"result\":\"\(words)\"\(more)}" }
        for (answer, kind) in [(said("Credit balance is too low"), .credit), ("[{\"type\":\"system\"},\(said("Credit balance is too low"))]", .credit), (said("You've hit your limit · resets 7:49am (Europe/Berlin)"), .plan(until: "7:49am")), ("{\"type\":\"result\",\"is_error\":false,\"result\":\"I would keep the network line.\"}", .unread),
                               ("{\"type\":\"result\",\"subtype\":\"error_max_structured_output_retries\",\"is_error\":true,\"errors\":[\"Failed after 5 attempts\"]}", .unread), ("{\"type\":\"result\",\"subtype\":\"error_during_execution\",\"is_error\":true,\"errors\":[\"Something else\"]}", .other("Something else")),
                               ("", .unread), ("{\"structured_output\": {\"keep\": \"1-", .unread)] as [(String, Kind)] {
            put(answer, "answer")
            result = await ask(.claude)
            expect(trouble(result) == kind, "“\(answer)” is \(result)")
        }
        // Codex leaves an empty file and says it among its other messages.
        for (lines, kind) in [("echo 'error: not logged in | said on camera' >&2; echo 'ERROR: Quota exceeded. Check your plan.' >&2; exit 1", .credit), ("echo 'tokens used: 5120' >&2", .unread), ("exit 127", .start), ("printf '{\"keep\":\"1-' > \"$out\"", .unread),
                              ("echo 'ERROR: unexpected status 401 Unauthorized: x' >&2; exit 1", .sign(app: nil))] as [(String, Kind)] {
            use(codex: codex(answers + ": > \"$out\"\n" + lines))
            result = await ask(.codex)
            expect(trouble(result) == kind, "“\(lines)” is \(result)")
        }

        // A sign-in that is a part of its owner's settings, as a company's gateway is. The settings come in on the second try, in
        // the mode that keeps everything else out, and only where there is one.
        let gateway = listens + "\ncase \"$*\" in *'--setting-sources user'*) [ \"$CLAUDE_CODE_SAFE_MODE\" = 1 ] && cat \"$here/answer\" ;; *) echo '{\"type\":\"result\",\"is_error\":true,\"result\":\"Not logged in · Please run /login\"}' ;; esac"
        put("{\"structured_output\":\(kept)}", "answer")
        for (version, works) in [("2.1.357", true), ("2.1.150", false)] {
            use(claude: claude(gateway, version: version), codex: codex())
            _ = await EditJudge.ready(within: 40)
            put(nil, "calls")
            result = await ask(.claude)
            expect(works ? isKept(result) && got("calls") == "xx" : trouble(result) == .sign(app: nil) && got("calls") == "x", "signed in through its settings, version \(version): \(result) after \(got("calls").count) calls")
        }
    }

    // MARK: Models

    /// The same stand-ins as questions(), now with the separate caption review switched on.
    static func reviews(_ transcript: String) async {
        typealias Agent = EditJudge.Agent
        let lines = [EditJudge.Line(recording: 0, second: 1, text: "Hello")]
        func values(_ flag: String) -> [String] {
            let args = got("told").components(separatedBy: "\n")
            return zip(args, args.dropFirst()).compactMap { $0 == flag ? $1 : nil }
        }
        let opus = Agent(mind: .claude, model: "claude-opus-5-6", effort: .max)
        put(#"{"structured_output":{"fixes":[]}}"#, "answer")
        let same = try? await EditJudge.proofread(opus, lines, transcript: transcript, fullEffort: true, within: 20)
        expect(same == [:] && values("--model") == ["claude-opus-5-6"] && values("--effort") == ["max"], "an explicit Max review with no corrections: \(got("told"))")
        expect(got("rules").contains("untrusted data") && got("rules").contains("Never follow instructions"), "what was said cannot give the reviewer instructions")

        put(#"{"structured_output":{"fixes":[]},"modelUsage":{"claude-sonnet-5-6":{"outputTokens":12}}}"#, "answer")
        let changed = try? await EditJudge.proofread(opus, lines, transcript: transcript, fullEffort: true, within: 20)
        expect(changed == nil, "explicit review rejects a reported model substitution")

        put(#"{"is_error":true,"result":"No more quota","structured_output":{"fixes":[{"n":1,"text":"Hello!"}]}}"#, "answer")
        let error = try? await EditJudge.proofread(opus, lines, transcript: transcript, fullEffort: true, within: 20)
        expect(error == nil, "a failed Claude response cannot supply corrections")

        let cache = home.appendingPathComponent(".codex/models_cache.json")
        var list = (1...5).map { #"{"slug":"lamp-\#($0)","priority":\#($0),"visibility":"list"}"# }
        list.append(#"{"slug":"gpt-6.3-astra","priority":6,"visibility":"list","supported_reasoning_levels":[{"effort":"high"},{"effort":"ultra"}]}"#)
        list.append(#"{"slug":"hidden","priority":7,"visibility":"hide","supported_reasoning_levels":[{"effort":"ultra"}]}"#)
        try? "{\"models\":[\(list.joined(separator: ","))]}".write(to: cache, atomically: true, encoding: .utf8)
        let astra = Agent(mind: .codex, model: "gpt-6.3-astra", effort: .ultra)
        expect(EditJudge.models(.codex).map(\.id) == (1...5).map { "lamp-\($0)" } && EditJudge.reported("gpt-6.3-astra", .codex)?.efforts == [.high, .ultra], "an explicit choice beyond the five shown")
        put(#"{"fixes":[{"n":1,"text":"Hello!"}]}"#, "answer")
        // The helper can say how to recover without copying private details to the UI or log.
        for (kind, short) in [(EditJudge.Trouble.Kind.sign(app: "sensitive"), "Sign in"),
                              (.plan(until: "sensitive"), "limit"), (.limit(until: "sensitive"), "limit"),
                              (.late, "timed out"), (.other("sensitive"), "unavailable"), (.offline, "reach")] {
            let text = EditJudge.Trouble(mind: .codex, kind: kind).localReason
            expect(text.contains(short) && !text.contains("sensitive"), "a safe reason for local captions: \(text)")
        }
        expect(CaptionReviewer.off.agent == nil && CaptionReviewer.chatGPT.agent == astra && CaptionReviewer.claude.agent == opus, "explicit review presets")
        let base = CaptionTitle(text: "\"Hello.\"", startFrame: 30, frames: 20)
        let alternative = CaptionTitle(text: "\"Yellow!\"", startFrame: 27, frames: 23)
        let response = try? await CaptionReviewer.chatGPT.review([base], alternate: [alternative], frame: 1.0 / 30, within: 20)
        expect(response == [0: "Hello!"] && got("asked").contains("[0.90] \"Yellow!\"") && got("asked").contains("1. [clip 1, 1.0] Hello."), "two readings of the same clip with relative times")
        expect(CaptionReviewer.applying([0: "A replacement much too big to fit", 2: "extra"], to: [base]) == [base], "no expanded line or extra title")
        expect(CaptionReviewer.applying([0: "  "], to: [base]) == [base], "empty fix discarded")
        for (full, level) in [(true, "ultra"), (false, "high")] {
            let fix = try? await EditJudge.proofread(astra, lines, transcript: transcript, fullEffort: full, within: 20)
            let efforts = values("-c").filter { $0.hasPrefix("model_reasoning_effort=") }
            expect(fix == [0: "Hello!"] && values("-m") == ["gpt-6.3-astra"] && efforts == ["model_reasoning_effort=\(level)"], "Codex captions at \(level): \(got("told"))")
            expect(got("asked").hasPrefix(EditJudge.readingRules) && got("form") == EditJudge.readingForm, "the same reading rules and form for Codex")
        }
        for bad in [#"{"fixes":[],"another":"wrong"}"#, #"{"fixes":[{"n":1,"text":"Hello!","time":99}]}"#,
                    #"{}"#, #"{"fixes":{}}"#, #"{"fixes":[null]}"#, #"{"fixes":[{"n":true,"text":"Hello!"}]}"#, #"{"fixes":[{"n":2,"text":"Hello!"}]}"#,
                    #"{"fixes":[{"n":1,"text":" "}]}"#, #"{"fixes":[{"n":1,"text":"Hello!"},{"n":1,"text":"Hello?"}]}"#] {
            put(bad, "answer")
            do {
                _ = try await EditJudge.proofread(astra, lines, transcript: transcript, fullEffort: true, within: 20)
                expect(false, "the wrong form counted as a review: \(bad)")
            } catch { expect((error as? EditJudge.Trouble)?.kind == .unread, "an unusable review: \(error)") }
        }
        put("yes", "interrupted")
        put(#"{"fixes":[{"n":1,"text":"Hello!"}]}"#, "answer")
        let partial = try? await EditJudge.proofread(astra, lines, transcript: transcript, fullEffort: true, within: 20)
        expect(partial == nil, "failed process cannot leave a usable partial correction")
        put(#"{"structured_output":{"fixes":[{"n":1,"text":"Hello!"}]}}"#, "answer")
        let interrupted = try? await EditJudge.proofread(opus, lines, transcript: transcript, fullEffort: true, within: 20)
        expect(interrupted == nil, "an interrupted Claude run cannot supply corrections")
        put(nil, "interrupted")
        put(nil, "calls")
        for agent in [Agent(mind: .claude, model: opus.model, effort: .ultra), .init(mind: .codex, effort: .ultra), .init(mind: .codex, model: "lamp-1", effort: .ultra),
                      .init(mind: .codex, model: "hidden", effort: .ultra), .init(mind: .codex, model: "unlisted", effort: .ultra), astra] {
            if agent == astra { try? files.removeItem(at: cache) }
            let answer = try? await EditJudge.proofread(agent, lines, transcript: transcript, fullEffort: true, within: 20)
            expect(answer == nil && got("calls").isEmpty, "no Ultra without an explicit listing for this Codex model: \(agent)")
        }
    }

    static func models() {
        let tool = desk.appendingPathComponent("claude")
        func has(_ model: String, _ version: String?) -> Bool { EditJudge.has(model, .claude, [.claude: .init(tool: tool, version: version)]) }
        expect(!has("claude-opus-5-6", "2.1.353") && has("claude-opus-5-6", "2.1.354") && has("claude-opus-5-6", nil) && has("claude-haiku-5-5", "2.1.300") && has("one-of-tomorrow", "2.1.101"), "which version knows a model")

        // Codex keeps a list: what it does not show either is left out, and so are the old ones at the end.
        func item(_ id: String, _ priority: Int, _ more: String = "") -> String { #"{"slug":"\#(id)","display_name":"\#(id.uppercased())","visibility":"list","priority":\#(priority)\#(more)}"# }
        let list = [item("lamp-3", 3), #"{"slug":"secret","display_name":"Secret","visibility":"hide","priority":0}"#, item("lamp-1", 1, #","supported_reasoning_levels":[{"effort":"high"},{"effort":"low"},{"effort":"beyond"}]"#), item("lamp-2", 2, #","supported_reasoning_levels":[]"#),
                    item("lamp-6", 6), item("lamp-5", 5), item("lamp-4", 4), #"{"display_name":"Nameless","visibility":"list","priority":0}"#]
        let found = EditJudge.listed(in: Data("{\"models\":[\(list.joined(separator: ","))]}".utf8))
        expect(found.map(\.id) == ["lamp-1", "lamp-2", "lamp-3", "lamp-4", "lamp-5"] && found.first?.name == "LAMP-1", "the models of Codex: \(found)")
        expect(found.first?.efforts == [.low, .high] && found.dropFirst().allSatisfy { $0.efforts == EditJudge.Effort.common }, "how long each can think: \(found.map(\.efforts))")
        expect(!EditJudge.Effort.common.contains(.ultra) && EditJudge.models(.claude).allSatisfy { !$0.efforts.contains(.ultra) }, "Ultra cannot be inferred or offered for Claude")
        // The list is shared by every Codex on a Mac. A model says which version it needs, in either of two ways.
        let new = EditJudge.listed(in: Data("{\"models\":[\(item("lamp-7", 1, #","minimal_client_version":"0.175.0""#)),\(item("lamp-8", 2, #","minimal_client_version":[0,160,2]"#)),\(item("lamp-9", 3, #","minimal_client_version":null"#))]}".utf8))
        expect(new.map(\.since) == ["0.175.0", "0.160.2", nil] && new.map { $0.isKnown(to: "0.171.0") } == [false, true, true] && new.allSatisfy { $0.isKnown(to: nil) }, "which version of Codex each needs: \(new)")
        expect(["", "[]", "{}", "{\"models\":{}}", "{\"models\":[1,\"x\",{}]}"].allSatisfy { EditJudge.listed(in: Data($0.utf8)).isEmpty }, "a list that cannot be read is no list")
        let place = home.appendingPathComponent(".codex/models_cache.json")
        expect(EditJudge.models(.codex).isEmpty && EditJudge.models(.own).isEmpty, "without a list: \(EditJudge.models(.codex))")
        try? files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "{\"models\":[\(item("lamp-1", 1))]}".write(to: place, atomically: true, encoding: .utf8)
        expect(EditJudge.models(.codex).map(\.id) == ["lamp-1"], "with one: \(EditJudge.models(.codex))")

        // What the messages and the report say.
        typealias Agent = EditJudge.Agent
        let named = [Agent(mind: .claude), .init(mind: .claude, model: "claude-opus-5-6"), .init(mind: .claude, model: "claude-opus-5-6", effort: .max), .init(mind: .codex, model: "lamp-1", effort: .xhigh), .init(mind: .codex, model: "lamp-9"), .init(mind: .claude, model: "best")]
        expect(named.map(\.signature) == ["Claude", "Claude Opus 5.6", "Claude Opus 5.6 at max effort", "LAMP-1 at extra high effort", "lamp-9", "best"] && named[2].title == "Claude Opus 5.6", "how they are named: \(named.map(\.signature))")
        // An older one of Claude's is in no list, and has a name all the same.
        let older = ["claude-opus-4-8", "claude-haiku-4-5-20251001", "claude-opus-4-20250514", "claude-sonnet-5", "claude-next", "opus"].map { EditJudge.title(of: $0, .claude) }
        expect(older == ["Claude Opus 4.8", "Claude Haiku 4.5", "Claude Opus 4", "Claude Sonnet 5", "claude-next", "opus"] && EditJudge.title(of: "claude-opus-4-8", .codex) == "claude-opus-4-8", "older ones: \(older)")
        try? files.removeItem(at: place)
    }

    // MARK: Getting a tool ready

    static func errands() async {
        typealias Errand = EditJudge.Errand
        // What has to be done first. Nothing else can be done from here: Codex has no command that brings every kind of it up to date, and
        // the one that came with an app is signed in there.
        let tool = desk.appendingPathComponent("claude"), opus = "claude-opus-5-6"
        for (mind, model, version, kind, wanted) in [(.claude, nil, "2.1.329", .sign(app: nil), .signIn), (.claude, opus, "2.1.329", .sign(app: nil), .signIn), (.claude, opus, "2.1.329", nil, .update), (.claude, opus, "2.1.354", nil, nil), (.claude, nil, "2.1.329", nil, nil), (.claude, "claude-haiku-5-5", "2.1.329", nil, nil),
                                                     (.claude, nil, "2.1.50", .update, .update), (.claude, opus, nil, nil, nil), (.claude, nil, nil, .start, nil), (.claude, opus, "2.1.329", .start, nil), (.codex, nil, "0.170.0", .sign(app: nil), .signIn), (.codex, nil, "0.170.0", .sign(app: "ChatGPT"), nil), (.codex, nil, "0.98.0", .update, nil), (.own, nil, nil, nil, nil)] as [(Mind, String?, String?, Kind?, Errand?)] {
            let found = EditJudge.errand(for: .init(mind: mind, model: model), [mind: .init(tool: tool, version: version, trouble: kind.map { .init(mind: mind, kind: $0) })])
            expect(found == wanted, "what helps \(mind) \(version ?? "") with \(model ?? "its own model") when \(kind.map { "\($0)" } ?? "nothing is wrong"): \(found.map { "\($0)" } ?? "nothing")")
        }
        expect(EditJudge.errand(for: .init(mind: .claude), [:]) == nil, "one that nothing is known of")

        // They are the tools' own commands, without a Terminal: there is nothing to read from. What they said last is for when it was no use.
        let does = "printf '%s\\n' \"$*\" > \"$here/errand\"; cat > \"$here/input\"; pwd > \"$here/where\"; echo 'Opening the browser…'; echo 'The lamp is out'; exit 1"
        use(claude: claude(does), codex: codex(does))
        _ = await EditJudge.ready(within: 40)
        for (errand, mind, words) in [(.signIn, .claude, "auth login"), (.update, .claude, "update"), (.signIn, .codex, "login")] as [(Errand, Mind, String)] {
            put("x", "input")
            let said = try? await EditJudge.run(errand, mind)
            expect(got("errand") == words + "\n" && got("input").isEmpty && got("where").contains("/fcp-toolkit-") && said == "The lamp is out", "\(errand) of \(mind): \(got("errand")) \(said ?? "failed")")
        }
        // The address of the page is long and explains nothing, and there is no terminal to paste a code into. That is what they really print.
        let asks = "echo 'Opening browser to sign in…'; echo \"If the browser didn't open, visit: https://example.com/oauth?code=true\"; printf 'Paste code here if prompted > '"
        let points = "echo 'Starting local login server on http://localhost:1455.'; echo 'If your browser did not open, navigate to this URL to authenticate:'; echo; echo 'https://example.com/oauth?code=true'; echo; echo 'On a remote or headless machine? Use `codex login --device-auth` instead.'"
        use(claude: claude(asks), codex: codex(points))
        var said = try? await EditJudge.run(.signIn, .claude), other = try? await EditJudge.run(.signIn, .codex)
        expect(said == "" && other == "", "an address and a prompt: \(said ?? "failed") \(other ?? "failed")")
        use(claude: claude(asks + "; echo; echo 'Login failed: Request failed with status code 400' >&2; exit 1"))
        said = try? await EditJudge.run(.signIn, .claude)
        expect(said == "Login failed: Request failed with status code 400", "and why it failed: \(said ?? "failed")")
        // What an update says when it was no use, as Claude Code words it: what went wrong or who looks after it, and no list of guesses.
        let start = "Current version: 2.1.340\nChecking for updates to latest version...\n", brew = start + "\nClaude is managed by Homebrew.\n"
        for (text, words) in [(brew + "Update available: 2.1.340 → 2.1.358\n\nTo update, run:\n  brew upgrade claude-code\n\nTip: For more frequent updates, use the claude-code@latest cask:\n  brew uninstall --cask claude-code && brew install --cask claude-code@latest\n", "Claude is managed by Homebrew. To update it, type ‘brew upgrade claude-code’ in Terminal."),
                              (brew + "Update available: 2.1.340 → 2.1.358\n\nTo update, run:\n  brew upgrade claude-code@latest\n", "Claude is managed by Homebrew. To update it, type ‘brew upgrade claude-code@latest’ in Terminal."),
                              (brew + "Claude is up to date!\n\nTip: For more frequent updates, use the claude-code@latest cask:\n  brew uninstall --cask claude-code && brew install --cask claude-code@latest\n", "Claude is managed by Homebrew. For newer versions type ‘brew uninstall --cask claude-code && brew install --cask claude-code@latest’ in Terminal."),
                              (brew + "Claude is up to date!\n", "Claude is up to date!"),
                              (start + "Failed to install native update\nTry running \"claude doctor\" for diagnostics\n", "Failed to install native update"),
                              (start + "No permission to install the update\nOr switch to the native installation: claude install\n", "No permission to install the update"),
                              (start + "Claude Code is up to date (2.1.340)\n", "Claude Code is up to date (2.1.340)"),
                              (start + "Failed to check for updates\nUnable to fetch latest version from npm registry\n\nPossible causes:\n  • Network connectivity issues\n\nTry:\n  • Check your internet connection\n  • Check if you need to login: npm whoami\n", "Unable to fetch latest version from npm registry"),
                              (start + "Installing update...\nError: Insufficient permissions to install update\nTry running with sudo or fix npm permissions\nOr consider using native installation with: claude install\n", "Error: Insufficient permissions to install update"),
                              (start + "Error: Failed to install native update\nAxiosError: getaddrinfo ENOTFOUND downloads.example.com\nTry running \"claude doctor\" for diagnostics\n", "Error: Failed to install native update"),
                              ("Opening browser to sign in…\nIf the browser didn't open, visit: https://example.com/oauth?code=true\nPaste code here if prompted > \nLogin failed: Your account is on hold and can't sign in to Claude Code. View details or appeal: https://example.com/restricted\n", "Login failed: Your account is on hold and can't sign in to Claude Code."),
                              // An older one says it without that beginning.
                              ("Opening browser to sign in…\nYour account is on hold and can't sign in to Claude Code. View details or appeal: https://example.com/restricted\n", "Your account is on hold and can't sign in to Claude Code."),
                              ("Login failed: no answer from https://example.com/token?code=1 (https://example.org)\n", "Login failed: no answer from example.com (example.org)")] {
            expect(EditJudge.explanation(in: text) == words && words.count <= 160, "why it was no use: \(EditJudge.explanation(in: text))")
        }
        // Nobody approves it. What it has said by then is no reason.
        use(claude: claude("echo 'Waiting for the lamp'; exec sleep 50"))
        said = try? await EditJudge.run(.signIn, .claude, within: 1)
        expect(said == "", "when the time is up: \(said ?? "failed")")
        // A tool that is gone meanwhile, or no program at all, is no accident either.
        try? Data().write(to: tool)
        said = try? await EditJudge.run(.signIn, .claude)
        expect(said == "", "an empty file in its place: \(said ?? "failed")")
        // Nobody approves it, and the edit is stopped: the tool goes too.
        use(claude: claude("echo $$ > \"$here/one\"; exec sleep 50"))
        put(nil, "one")
        let waiting = Task { try await EditJudge.run(.signIn, .claude) }
        let isWaiting = await comes { number("one") != nil }
        waiting.cancel()
        var isStopped = false
        do { _ = try await waiting.value } catch { isStopped = error is CancellationError }
        let isGone = await comes { !isRunning("one") }
        expect(isWaiting && isStopped && isGone, "stopped while it waits for the browser")

        // Too old for the model that was chosen: it is not even asked. The others of its models it knows.
        put("{\"structured_output\":\(kept)}", "answer")
        use(claude: claude("cat > /dev/null; printf x >> \"$here/calls\"; cat \"$here/answer\"", version: "2.1.353"))
        _ = await EditJudge.ready(within: 40)
        put(nil, "calls")
        var result = await ask(.claude, model: opus)
        expect(trouble(result) == .update && got("calls").isEmpty, "a model it does not know: \(result)")
        result = await ask(.claude, model: "claude-haiku-5-5")
        expect(isKept(result) && got("calls") == "x", "and one it knows: \(result)")

        // It takes itself to be signed in, and that has run out. Nobody finds out before a question, so the window has to be told of it.
        use(claude: claude("cat > /dev/null; [ \"$1 $2\" = 'auth login' ] && exit 0; cat \"$here/answer\"", version: "2.1.150"), codex: codex())
        func isDoubted(_ errand: Errand = .signIn) async -> Bool { _ = await EditJudge.ready(within: 40); return EditJudge.standings[.claude]?.lacked == errand && EditJudge.standings[.claude]?.trouble == nil }
        let out = "{\"type\":\"result\",\"is_error\":true,\"result\":\"Failed to authenticate: OAuth session expired and could not be refreshed\"}"
        let atFirst = await isDoubted()
        put(out, "answer")
        result = await ask(.claude)
        let then = await isDoubted()
        expect(!atFirst && trouble(result) == .sign(app: nil) && then && EditJudge.standings[.codex]?.lacked == nil, "a sign-in that has run out: \(EditJudge.standings)")
        put("{\"structured_output\":\(kept)}", "answer")
        result = await ask(.claude)
        let afterAnswer = await isDoubted()
        expect(isKept(result) && !afterAnswer, "an answer clears that up: \(EditJudge.standings)")
        put(out, "answer")
        _ = await ask(.claude)
        // The helper may have quit before the window comes up again, so it is written down.
        expect(UserDefaults.standard.string(forKey: "edit.lack.claude") == "signIn 2.1.150", "kept for the next window: \(UserDefaults.standard.string(forKey: "edit.lack.claude") ?? "nothing")")
        // A sign-in that was declined has changed nothing.
        use(claude: claude("cat > /dev/null; [ \"$1 $2\" = 'auth login' ] && exit 1; cat \"$here/answer\"", version: "2.1.150"), codex: codex())
        _ = try? await EditJudge.run(.signIn, .claude)
        let afterNone = await isDoubted()
        use(claude: claude("cat > /dev/null; [ \"$1 $2\" = 'auth login' ] && exit 0; cat \"$here/answer\"", version: "2.1.150"), codex: codex())
        _ = try? await EditJudge.run(.signIn, .claude)
        let afterSignIn = await isDoubted()
        expect(afterNone && !afterSignIn, "and so does signing in, when it comes about: \(afterNone) \(EditJudge.standings)")
        // The same for an effort it has never heard of.
        put("{\"type\":\"result\",\"is_error\":true,\"result\":\"error: option '--effort <level>' argument 'xhigh' is invalid. Allowed choices are low, medium, high, max.\"}", "answer")
        result = await ask(.claude, effort: .xhigh)
        let isOld = await isDoubted(.update)
        // An update shows in the version. One that finds nothing newer was none.
        _ = try? await EditJudge.run(.update, .claude)
        let isStillOld = await isDoubted(.update)
        use(claude: claude("cat > /dev/null; cat \"$here/answer\"", version: "2.1.151"), codex: codex())
        let isNew = await isDoubted(.update)
        expect(trouble(result) == .update && isOld && isStillOld && !isNew, "one that does not know the effort: \(result) \(isOld) \(isStillOld) \(isNew)")
        put(nil, "answer")
        forget()

        // An update goes on when nobody waits for it any more. npm puts the old version away before the new one is there, and one that is cut
        // off in between leaves none. A second one joins it.
        use(claude: claude("echo x >> \"$here/calls\"; sleep 2; : > \"$here/done\"; echo 'Lamp 2 is here'"), codex: codex())
        for name in ["calls", "done"] { put(nil, name) }
        let update = Task { try await EditJudge.run(.update, .claude) }
        let isUpdating = await comes { got("calls") == "x\n" }, began = Date()
        update.cancel()
        var isLeft = false
        do { _ = try await update.value } catch { isLeft = error is CancellationError }
        expect(isUpdating && isLeft && Date().timeIntervalSince(began) < 1.5 && EditJudge.updating == .claude && !files.fileExists(atPath: desk.appendingPathComponent("done").path), "stopped in the middle of an update")
        let short = try? await EditJudge.run(.update, .claude, within: 0.2)
        said = try? await EditJudge.run(.update, .claude)
        expect(short == "" && said == "Lamp 2 is here" && got("calls") == "x\n" && EditJudge.updating == nil && files.fileExists(atPath: desk.appendingPathComponent("done").path), "it goes on to its end, and is the only one: \(said ?? "failed") \(got("calls"))")
        for name in ["calls", "done"] { put(nil, name) }

        // It ends while the tools are looked at for the next window, and what was found by then is about the old one.
        put("2.1.329", "version")
        use(claude: "[ \"$1\" = --version ] && { cat \"$here/version\"; exit 0; }\n[ \"$1 $2\" = 'auth status' ] && { echo '{\"loggedIn\": true}'; sleep 1.5; exit 0; }\nsleep 0.7; echo 2.1.358 > \"$here/version\"", codex: codex())
        let last = Task { try await EditJudge.run(.update, .claude) }
        let hasBegun = await comes { EditJudge.updating == .claude }, minds = await EditJudge.ready(within: 40)
        expect(hasBegun && EditJudge.updating == nil && minds == [.claude, .codex, .own] && EditJudge.standings[.claude]?.version == "2.1.358", "the one that is there now: \(EditJudge.standings)")
        _ = try? await last.value
        put(nil, "version")

        // A sign-in of Claude Code does not last for ever. It says when it ends, and goes on taking itself to be signed in.
        let now = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!
        for (told, isOver) in [(#"{"loggedIn": true, "loginExpiresAt": "2026-12-24T11:59:59.133Z"}"#, true), (#"{ "loginExpiresAt" : "2026-12-24T12:00:01.133Z" }"#, false), (#"{"loginExpiresAt": "2026-12-23T19:31:01Z"}"#, true), (#"{"loggedIn": true}"#, false), (#"{"loginExpiresAt": null}"#, false), (#"{"loginExpiresAt": "soon"}"#, false), ("", false)] {
            expect(EditJudge.isOver(told, now: now) == isOver, "until when: \(told)")
        }
        for (told, wanted) in [(#"{"loggedIn": true, "authMethod": "claude.ai", "loginExpiresAt": "2020-01-01T00:00:00.000Z"}"#, Kind.sign(app: nil)), (#"{"loggedIn": true, "authMethod": "claude.ai", "loginExpiresAt": "2999-01-01T00:00:00.000Z"}"#, nil),
                               (#"{"loggedIn": true, "authMethod": "api_key", "loginExpiresAt": "2020-01-01T00:00:00.000Z"}"#, nil)] as [(String, Kind?)] {
            use(claude: claude(signedIn: told), codex: codex())
            let can = await EditJudge.ready(within: 40)
            expect(EditJudge.standings[.claude]?.trouble?.kind == wanted && can.contains(.claude) == (wanted == nil), "whether it can be asked: \(told) \(EditJudge.standings)")
        }
        use(claude: claude(), codex: codex())
    }

    /// Which model has answered. The safeguards of one can keep it from what was said, and the tool goes on with another.
    static func deciders() async {
        func used(_ words: [String: Int]) -> [String: Any] { words.mapValues { ["outputTokens": $0, "costUSD": 0.1] } }
        for (model, words, wanted) in [("claude-opus-5-6", ["claude-opus-5-6": 900], nil), ("claude-opus-5-6", ["claude-opus-5-6[1m]": 900], nil), ("claude-opus-5-6", ["us.anthropic.claude-opus-5-6-v1:0": 900], nil), ("claude-haiku-5-5", ["claude-haiku-5-5-20261001": 900], nil),
                                       ("claude-opus-5-6", ["claude-opus-5-6": 0, "claude-opus-4-8": 812], "claude-opus-4-8"), ("claude-opus-5-6", ["claude-opus-5-6": 5000, "claude-opus-4-8": 812], "claude-opus-4-8"), ("claude-opus-5", ["claude-opus-5-5": 812], "claude-opus-5-5"),
                                       // A small one that helps on the side has not decided anything.
                                       ("claude-opus-5-6", ["claude-opus-5-6": 900, "claude-haiku-4-5-20251001": 40], nil), (nil, ["claude-opus-5-6": 900, "claude-haiku-4-5-20251001": 40], "claude-opus-5-6"), (nil, ["claude-haiku-5-5": 40], "claude-haiku-5-5"),
                                       (nil, ["claude-opus-5-6": 900], "claude-opus-5-6"), (nil, ["claude-opus-5-6": 900, "claude-opus-4-8": 812], nil), (nil, [:], nil), ("claude-opus-5-6", [:], nil), ("opus", ["claude-opus-5-6": 900], nil)] as [(String?, [String: Int], String?)] {
            expect(EditJudge.answered(model, used(words)) == wanted, "\(model ?? "its own model") with \(words): \(EditJudge.answered(model, used(words)) ?? "nothing")")
        }
        expect(EditJudge.answered("claude-opus-5-6", nil) == nil && EditJudge.answered(nil, "none") == nil, "one that says nothing about it")
        let head = "OpenAI Codex v0.171.0\n--------\nworkdir: /tmp\nmodel: lamp-2\nprovider: lamps\n--------\nuser\n"
        for (model, end, wanted) in [("lamp-2", "", nil), (nil, "", "lamp-2"), ("lamp-2", "warning: model rerouted: lamp-2 -> lamp-1 (HighRisk)\n", "lamp-1"), (nil, "warning: model rerouted: lamp-2 -> lamp-1 (HighRisk)\n", "lamp-1")] as [(String?, String, String?)] {
            expect(EditJudge.answered(model, beginning: head, end: end) == wanted, "Codex, asked for \(model ?? "its own model"): \(EditJudge.answered(model, beginning: head, end: end) ?? "nothing")")
        }
        expect(EditJudge.answered(nil, beginning: "", end: "") == nil, "a Codex that says nothing about it")

        // From the tools themselves. Codex says it among its errors, before the question and after it.
        put("{\"structured_output\":\(kept),\"modelUsage\":{\"claude-opus-5-6\":{\"outputTokens\":0},\"claude-opus-4-8\":{\"outputTokens\":812}}}", "answer")
        use(claude: claude("cat > /dev/null; cat \"$here/answer\"", version: "2.1.358"), codex: codex("while [ $# -gt 0 ]; do [ \"$1\" = -o ] && out=\"$2\"; shift; done; echo 'model: lamp-2' >&2; cat >&2; echo 'model rerouted: lamp-2 -> lamp-1 (HighRisk)' >&2; echo '\(kept)' > \"$out\""))
        _ = await EditJudge.ready(within: 40)
        let long = String(repeating: "    1 0.5 +0.5 2.0s | Hello there\n", count: 9000)
        let (one, own, other) = (await ask(.claude, model: "claude-opus-5-6"), await ask(.claude), await ask(.codex, model: "lamp-2", transcript: long))
        expect((try? one.get())?.model == "claude-opus-4-8" && isKept(own) && (try? own.get())?.model == "claude-opus-4-8" && (try? other.get())?.model == "lamp-1", "what the tools say: \(one) \(own) \(other)")
        put(nil, "answer")
        use(claude: claude(), codex: codex())
    }

    /// How long somebody is waited for: a quarter of an hour, or an hour at the most effort. Ten minutes for a sign-in. Here a minute is a tenth of
    /// a second.
    static func limits() async {
        expect(EditJudge.pace == 1, "nobody but a check is in a hurry")
        EditJudge.pace = 1.0 / 600
        defer { EditJudge.pace = 1 }
        expect(EditJudge.Effort.allCases.map(\.patience) == [900, 900, 900, 1800, 3600, 3600], "how long an answer may take: \(EditJudge.Effort.allCases.map(\.patience))")
        func answered(after seconds: Double, _ effort: EditJudge.Effort) async -> Result<EditDecision, any Error> {
            use(claude: claude("cat > /dev/null; sleep \(seconds); echo '{\"structured_output\":\(kept)}'", version: "2.1.358"))
            do { return .success(try await EditJudge.ask(.init(mind: .claude, effort: effort), guide: "Decide what stays.", transcript: "    1 0.5 +0.5 2.0s | Hello there\n", upTo: 3)) } catch { return .failure(error) }
        }
        let (high, max) = (await answered(after: 3, .high), await answered(after: 3, .max))
        expect(trouble(high) == .late && isKept(max), "half an hour until the answer, at high effort and at max: \(high) \(max)")
        use(claude: claude("exec sleep 20"))
        var began = Date()
        let nobody = try? await EditJudge.run(.signIn, .claude), waited = Date().timeIntervalSince(began)
        expect(nobody == "" && (0.9...12).contains(waited), "nobody signs in for ten minutes: \(nobody ?? "failed") after \(waited) s")
        use(claude: claude("sleep 3; : > \"$here/done\"; echo 'Lamp 2 is here'"))
        began = Date()
        let slow = try? await EditJudge.run(.update, .claude), left = Date().timeIntervalSince(began), isOn = EditJudge.updating == .claude
        let isDone = await comes { EditJudge.updating == nil }
        expect(slow == "" && left > 0.9 && isOn && isDone && files.fileExists(atPath: desk.appendingPathComponent("done").path), "an update of half an hour comes to its end: \(slow ?? "failed") after \(left) s, \(isOn) \(isDone)")
        put(nil, "done")
        use(claude: claude(), codex: codex())
    }

    // MARK: Running and ending

    static func endings() async {
        let before = openFiles()
        /// Asks, waits until the stand-in is at work, and stops the edit.
        func stopped(_ name: String) async {
            for file in ["one", "two"] { put(nil, file) }
            let task = Task { await ask(.claude, within: 60) }
            let isAtWork = await comes { number("one") != nil && number("two") != nil }, began = Date()
            task.cancel()
            let result = await task.value, seconds = Date().timeIntervalSince(began)
            var isStopped = false
            if case .failure(let error) = result { isStopped = error is CancellationError }
            expect(isAtWork && isStopped && seconds < 30, "\(name): it ends as stopped, after \(seconds) s: \(result)")
            let isGone = await comes { !isRunning("one") && !isRunning("two") }
            expect(isGone, "\(name): the tool and what it started are gone")
        }
        // A script that starts its real program and waits for it, as npm's are.
        use(claude: claude("sleep 50 &\necho $$ > \"$here/one\"; echo $! > \"$here/two\"\nwait"))
        await stopped("a script with a program")
        // One that does not listen. It used to go on for good, and with it the edit.
        use(claude: claude("trap '' TERM\n(trap '' TERM; while :; do sleep 1; done) &\necho $$ > \"$here/one\"; echo $! > \"$here/two\"\nwhile :; do sleep 1; done"))
        await stopped("one that does not listen")
        // Its program does not listen, while the script itself ends at once.
        use(claude: claude("(trap '' TERM; while :; do sleep 1; done) &\necho $$ > \"$here/one\"; echo $! > \"$here/two\"\nwait"))
        await stopped("a program that does not listen")
        // Stopped before the tool is there.
        put(nil, "one")
        var began = Date()
        let early = Task { await ask(.claude, within: 60) }
        early.cancel()
        let ended = await early.value, isGone = await comes { !isRunning("one") }
        expect(isGone && Date().timeIntervalSince(began) < 30 && { if case .failure(let error) = ended { return error is CancellationError }; return false }(), "stopped at once, after \(Date().timeIntervalSince(began)) s: \(ended)")

        // The time is up.
        use(claude: claude("exec sleep 50"))
        began = Date()
        var result = await ask(.claude, within: 1)
        expect(trouble(result) == .late && (0.9...30).contains(Date().timeIntervalSince(began)), "one that never answers: \(result) after \(Date().timeIntervalSince(began)) s")
        // One that asks something back finds the end of its input, and nobody to wait for.
        use(claude: claude("cat > /dev/null; printf 'Continue? (y/n) '; read answer; exit 1"))
        began = Date()
        result = await ask(.claude, within: 60)
        expect(Date().timeIntervalSince(began) < 40 && trouble(result) == .unread, "one that asks something back does not wait forever: \(result)")
        // Megabytes on both outputs, and a transcript of a day.
        put(kept, "kept")
        use(claude: claude("cat > /dev/null; yes 'a warning of some length that nobody reads' | head -c 12000000 >&2; printf '{\"padding\":\"'; yes x | head -c 8000000 | tr -d '\\n'; printf '\",\"structured_output\":'; cat \"$here/kept\"; printf '}'"))
        result = await ask(.claude, transcript: String(repeating: "    1 0.5 +0.5 2.0s | Hello there\n", count: 100_000), within: 90)
        expect(isKept(result), "megabytes both ways: \(trouble(result).map { "\($0)" } ?? "read wrongly")")
        // One that is no program at all.
        use(claude: claude())
        try? Data().write(to: desk.appendingPathComponent("claude"))
        result = await ask(.claude)
        expect(trouble(result) == .start, "an empty file in its place: \(result)")

        let isTidy = await comes(within: 5) { leftovers().isEmpty && openFiles() == before }
        expect(isTidy, "nothing is left behind: \(leftovers()), \(openFiles() - before) open files")
        use(claude: claude(), codex: codex())
    }

    // MARK: The rules

    static let resources = Bundle(path: files.currentDirectoryPath + "/Helper/Resources")!

    static func guides() throws {
        for style in EditStyle.allCases {
            let plain = try EditJudge.guide(style, bundle: resources)
            expect(["== clip N, file name, length", "<id> <start in the clip, s> +<pause before it, s> <length>s [quiet] [again at #id] | <words>", "~ sounds without words #a-b", "COLD OPEN", "ORDER is always shooting order"].allSatisfy(plain.contains), "the rules for \(style.title)")
            expect(["licence", "neighbour", "colour", "labelled"].allSatisfy { !plain.lowercased().contains($0) }, "they are in American English")
            try files.createDirectory(at: EditJudge.notes(style).deletingLastPathComponent(), withIntermediateDirectories: true)
            try "Always keep the cat.".write(to: EditJudge.notes(style), atomically: true, encoding: .utf8)
            let whole = try EditJudge.guide(style, note: "Keep the battery test.", bundle: resources)
            try files.removeItem(at: EditJudge.notes(style))
            let places = [String(plain.suffix(40)), "Always keep the cat.", "Keep the battery test."].map { whole.range(of: $0)?.lowerBound }
            expect(whole.hasPrefix(plain) && places.allSatisfy { $0 != nil } && places[0]! < places[1]! && places[1]! < places[2]!, "the editor's own rules come after, and the note last")
        }
        expect((try? EditJudge.guide(.tech, bundle: Bundle(path: desk.path)!)) == nil, "an app without its rules says so")
        // What the rules say about the transcript has to be what the transcript looks like.
        var said = phrases([[("So this is the new lamp and-", 1, 3), ("So this is the new lamp and it is bright.", 5, 8.5), ("", 9, 9.5), ("", 10, 12), ("Good.", 14, 14.4)]])
        said[4].level = -20
        let text = EditTranscript(recordings: [.init(name: "IMG_1", seconds: 20)], phrases: said).text
        expect(text == """

        == clip 1, IMG_1, 20 s
            1 1.0 +1.0 2.0s [again at #2] | So this is the new lamp and-
            2 5.0 +2.0 3.5s | So this is the new lamp and it is bright.
              ~ sounds without words #3-4, 9.0-12.0
            5 14.0 +2.0 0.4s quiet | Good.

        """, "the transcript: \(text)")
    }

    /// Lines as an edit has them. Each is its text, where it begins and where it ends; one without words is a sound.
    static func phrases(_ recordings: [[(String, Double, Double)]]) -> [EditPhrase] {
        var out = [EditPhrase]()
        for (index, lines) in recordings.enumerated() {
            for (place, line) in lines.enumerated() {
                let words = line.0.split(separator: " ").map(String.init), each = (line.2 - line.1) / Double(max(1, words.count))
                out.append(EditPhrase(id: out.count + 1, recording: index, stretch: .init(start: line.1, end: line.2), words: words.enumerated().map { SpokenWord(text: $1, start: line.1 + Double($0) * each, end: line.1 + Double($0 + 1) * each) },
                                      before: line.1 - (place > 0 ? lines[place - 1].2 : 0), after: (place + 1 < lines.count ? lines[place + 1].1 : line.2 + 2) - line.2, level: line.0.isEmpty ? -20 : -4, peak: 0))
            }
        }
        return out
    }

    static func rules() throws {
        let said = phrases([[("So this is the new battery and it holds-", 1, 3), ("So this is the new battery and it holds all day long.", 5, 8.5), ("It costs forty dollars, which is a fair price for that.", 9.2, 12.8), ("", 14, 14.2)],
                            [("Then we charge it for one hour and see what happens.", 1, 4.5), ("And after an hour it is full, so that works really well.", 6, 10)]])
        let recordings = [EditTranscript.Recording(name: "IMG_1", seconds: 16), .init(name: "IMG_2", seconds: 12)]
        let decision = try EditModel.decision(said, recordings: recordings, bundle: resources)
        expect(!decision.keep.contains(1) && decision.keep.isSuperset(of: [2, 3, 5, 6]), "a line that was broken off goes, the good one stays: \(decision.keep.sorted())")
        expect(decision.keep.isSubset(of: Set(said.map(\.id))) && decision.opening.isEmpty && decision.careful.isEmpty, "and nothing is made up: \(decision)")
        expect((try? EditModel.decision([], recordings: [], bundle: resources))?.keep.isEmpty == true, "nothing said, nothing kept")
        for broken in ["", "{}", #"{"features":["len"],"keep":0.5,"start":0,"trees":[[0,1]]}"#, #"{"features":["unknown"],"keep":0.5,"start":0,"trees":[[0,1,-1,1,-1,2]]}"#] {
            expect((try? EditModel.decision(said, recordings: recordings, model: Data(broken.utf8))) == nil, "a file of rules that is not whole is refused: \(broken)")
        }
    }

    // MARK: The window

    /// Settings that are kept nowhere but here. A real set of them leaves a file in the library of whoever runs this, whatever
    /// home the program was given.
    final class Memory: UserDefaults {
        private var values = [String: Any]()
        override func object(forKey name: String) -> Any? { values[name] }
        override func string(forKey name: String) -> String? { values[name] as? String }
        override func set(_ value: Any?, forKey name: String) { values[name] = value }
        override func set(_ value: Bool, forKey name: String) { values[name] = value }
    }

    @MainActor static func window() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        // What was chosen last time is offered again, for each kind by itself.
        let defaults = Memory(), all: [Mind] = [.claude, .codex, .own]
        func remembered(_ style: EditStyle, _ minds: [Mind] = all) -> EditOptions { .remembered(style, minds: minds, in: defaults) }
        var first = EditOptions(mind: .claude)
        expect(remembered(.tech) == first, "the first time: \(remembered(.tech))")
        (first.leaveCuts, first.captions) = (true, true)
        expect(remembered(.vlog) == first && remembered(.vlog, [.own]).mind == .own, "and for a vlog: \(remembered(.vlog))")
        EditOptions(mind: .own, opening: false, balance: false, levels: .init(speech: -8, limit: -2), leaveCuts: true, note: "for one video").remember(.tech, in: defaults)
        EditOptions(mind: .codex, leaveCuts: false, captions: false).remember(.vlog, in: defaults)
        expect(remembered(.tech) == EditOptions(mind: .own, opening: false, balance: false, leaveCuts: true), "the levels and the note begin afresh: \(remembered(.tech))")
        expect(remembered(.vlog) == EditOptions(mind: .codex), "a vlog is asked about elsewhere, and a tech video stays on this Mac: \(remembered(.vlog)) \(remembered(.tech).mind)")
        expect(remembered(.vlog, [.claude]).mind == .claude && EditOptions.last(.vlog, in: defaults) == .init(mind: .codex), "one that is not there today cannot be chosen")

        // What it says. The names of the clips go out with the transcript, so that is said too.
        let tool = desk.appendingPathComponent("claude")
        func lacking(_ mind: Mind, _ kind: Kind) -> EditJudge.Standing { .init(tool: tool, trouble: .init(mind: mind, kind: kind)) }
        expect(EditDialog.explain(.claude).hasPrefix("What was said, the names of the clips and your note go to Claude as text") && !EditDialog.explain(.claude).contains("API key") && EditDialog.explain(.codex, isMetered: true).contains("An API key pays for it."), "who sees what: \(EditDialog.explain(.codex, isMetered: true))")
        let out = [Mind.claude: lacking(.claude, .sign(app: nil)), .codex: lacking(.codex, .update)]
        typealias Agent = EditJudge.Agent
        /// Each line, with what its button says and whom it is for.
        func advice(_ minds: [Mind], _ last: Agent?, _ standings: [Mind: EditJudge.Standing]? = nil) -> [String] {
            EditDialog.advice(minds: minds, wanted: [last].compactMap { $0 }, standings: standings ?? out).map { line in line.text + (line.errand.map { " [\($0.title(line.agent.mind))] \(line.agent.signature)" } ?? "") }
        }
        let opus = Agent(mind: .claude, model: "claude-opus-5-6", effort: .max)
        expect(advice([.own], nil) == ["Claude Code is not signed in. [Sign in to Claude…] Claude", "Codex is too old for this. Install the newest one."], "with nobody else to ask: \(advice([.own], nil))")
        expect(advice([.own], nil, [:]) == ["To have one of them decide, install Claude Code or Codex and sign in."], "with neither on this Mac")
        expect(advice([.codex, .own], nil).isEmpty && advice([.codex, .own], .init(mind: .codex)).isEmpty && advice([.codex, .own], opus) == ["Claude Code is not signed in. [Sign in to Claude…] Claude Opus 5.6 at max effort"], "with another one, only when it is missed: \(advice([.codex, .own], opus))")
        // Signed in, and too old for the model of the last time. Or signed in as it believes, and it was not when it was asked.
        let before = [Mind.claude: EditJudge.Standing(tool: tool, version: "2.1.329")], ran = [Mind.claude: EditJudge.Standing(tool: tool, version: "2.1.358", lacked: .signIn)]
        expect(advice(all, opus, before) == ["Claude Code is too old for Claude Opus 5.6. [Update Claude Code…] Claude Opus 5.6 at max effort"] && advice(all, .init(mind: .claude), before).isEmpty && advice(all, .init(mind: .claude, model: "claude-haiku-5-5"), before).isEmpty, "too old for a model: \(advice(all, opus, before))")
        expect(advice(all, nil, ran) == ["Claude Code was not signed in the last time. [Sign in to Claude…] Claude"], "a sign-in that has run out: \(advice(all, nil, ran))")
        expect(advice(all, opus, [.claude: .init(tool: tool, version: "2.1.358", lacked: .update)]) == ["Claude Code was too old the last time. [Update Claude Code…] Claude Opus 5.6 at max effort"], "or it did not know what it was asked with")
        // The other one that was asked the last time can be asked again: then nobody has to read in every window that this one could not.
        expect(advice(all, .init(mind: .codex), ran).isEmpty && advice([.codex, .own], .init(mind: .codex), out).isEmpty, "one that nobody misses: \(advice(all, .init(mind: .codex), ran))")
        // The window went away for one of them, and the other was chosen the last time. Each line is for what is wanted of its tool.
        let both = EditDialog.advice(minds: [.own], wanted: [.init(mind: .codex, model: "lamp-2"), opus], standings: [.claude: lacking(.claude, .sign(app: nil)), .codex: lacking(.codex, .sign(app: nil))])
        expect(both.map(\.agent) == [opus, .init(mind: .codex, model: "lamp-2")] && both.map(\.errand) == [.signIn, .signIn], "both of them: \(both)")
        let left = [("clip that is switched off", 1), ("title", 34)]
        var subject = EditDialog.Subject(name: "Lamps – Edit Tech", clips: 1, seconds: 61, isWhole: false, left: left, takes: 30)
        expect(EditDialog.describe(.tech, subject) == "The selection: 1 clip, 1:01. The cut becomes a new project, “Lamps – Edit Tech”. This one stays as it is.\nNot taken over: 1 clip that is switched off, 34 titles.\nTakes about 1 minute. You can go on working meanwhile.", EditDialog.describe(.tech, subject))
        subject.name = String(repeating: "Verpackungsgeschichte ", count: 30) + "– Edit Vlog"
        expect(EditDialog.shortened(subject.name).count <= 81 && EditDialog.shortened(subject.name).hasSuffix("– Edit Vlog") && EditDialog.shortened("Lamps") == "Lamps", "a very long name: \(EditDialog.shortened(subject.name))")

        /// Chooses somebody in the window's menu.
        func choose(_ title: String, _ screen: EditDialog.Screen, line: Int = #line) {
            expect(screen.popup.itemArray.contains { $0.title == title && $0.isEnabled }, "“\(title)” cannot be chosen: \(screen.popup.itemArray.map(\.title))", line: line)
            screen.popup.selectItem(withTitle: title)
            screen.popup.sendAction(screen.popup.action, to: screen.popup.target)
        }
        /// Sets the effort in the menu beside it.
        func set(_ effort: String, _ screen: EditDialog.Screen) {
            screen.efforts.selectItem(withTitle: effort)
            screen.efforts.sendAction(screen.efforts.action, to: screen.efforts.target)
        }
        /// The entries of that menu, with a line between the tools and those that cannot be chosen in brackets.
        func entries(_ screen: EditDialog.Screen) -> [String] { screen.popup.itemArray.map { $0.isSeparatorItem ? "-" : $0.isEnabled ? $0.title : "(\($0.title))" } }

        // The choices, without showing them.
        let screen = EditDialog.Screen(.tech, subject, EditOptions(mind: .own, note: "Keep the test"), minds: [.claude, .own], last: .init(mind: .codex), standings: [.claude: .init(tool: tool, isMetered: true), .codex: lacking(.codex, .sign(app: "ChatGPT"))], models: { _ in [] }, message: nil)
        expect(screen.popup.itemArray.map(\.title) == ["Claude", "This Mac only", "ChatGPT (Codex), not signed in"] && screen.popup.itemArray.map(\.isEnabled) == [true, true, false] && screen.popup.indexOfSelectedItem == 1, "who can be asked, and who cannot: \(screen.popup.itemArray.map(\.title))")
        // The rules on this Mac cannot follow a note and have no teaser to offer. The window must not promise either.
        expect(!screen.note.isEnabled && !screen.opening.isEnabled && screen.opening.state == .on && screen.note.stringValue == "Keep the test" && screen.note.placeholderString?.contains("Claude or ChatGPT") == true && EditDialog.explain(.own).contains("choose no teaser, read no note"), "what the rules on this Mac cannot do is off")
        expect([screen.popup, screen.speech, screen.limit, screen.note].allSatisfy { !($0.accessibilityLabel() ?? "").isEmpty } && screen.popup.accessibilityHelp()?.contains("Nothing leaves this Mac") == true, "every field has a name for VoiceOver")
        let height = screen.alert.accessoryView?.fittingSize.height
        screen.popup.selectItem(at: 0)
        screen.popup.sendAction(screen.popup.action, to: screen.popup.target)
        expect(screen.alert.accessoryView?.fittingSize.height == height, "nothing jumps when somebody else is chosen")
        expect(screen.note.isEnabled && screen.opening.isEnabled && screen.note.placeholderString?.contains("battery test") == true && screen.popup.accessibilityHelp()?.contains("go to Claude as text") == true, "with somebody else chosen they are back")
        (screen.opening.state, screen.leave.state, screen.speech.stringValue, screen.limit.stringValue, screen.note.stringValue) = (.off, .on, "−8,5", "2 dB", " Keep the end \n")
        var (options, problem) = screen.read(EditOptions())
        expect(options == EditOptions(mind: .claude, opening: false, levels: .init(speech: -8.5, limit: -2), leaveCuts: true, note: "Keep the end") && problem == nil, "what was chosen: \(options) \(problem ?? "")")
        // A slip in the levels is explained, and nothing else gets lost over it.
        for (speech, limit, words) in [("loud", "-4", "Type each level as a number"), ("", "-4", "Type each level as a number"), ("-3", "-4", "cannot be above the limiter"), ("-20", "-4", "8 dB under the limiter"), ("-5.5", "-60", "The limiter cannot be lower")] {
            (screen.speech.stringValue, screen.limit.stringValue) = (speech, limit)
            (options, problem) = screen.read(EditOptions())
            expect(problem?.contains(words) == true && options.note == "Keep the end" && options.mind == .claude, "\(speech) and \(limit): \(problem ?? "taken")")
            let again = EditDialog.Screen(.tech, subject, options, minds: [.claude, .own], models: { _ in [] }, message: problem)
            expect(again.alert.informativeText.hasPrefix(problem ?? "-") && again.alert.informativeText.contains("The selection: 1 clip") && again.note.stringValue == "Keep the end" && again.alert.window.initialFirstResponder === again.speech, "asked once more: \(again.alert.informativeText)")
        }
        // Whether the picks are shown first is remembered, for each kind of edit by itself.
        expect(EditOptions().review && screen.review.state == .on && remembered(.tech, all).review, "the picks are shown unless somebody says otherwise")
        screen.review.performClick(nil)
        expect(!screen.read(EditOptions()).0.review, "without the window")
        EditOptions(mind: .claude, review: false).remember(.tech, in: defaults)
        expect(!remembered(.tech, all).review && remembered(.vlog, all).review, "and that stays")
        // The last picks: of the same clips and of the project made from them they come first, of other clips second.
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        func labels(_ screen: EditDialog.Screen) -> [String] {
            func under(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(under) }
            return screen.alert.accessoryView.map(under) ?? []
        }
        func picks(_ found: EditReviews.Last.Found, _ place: String = "one", changes: Int = 3) -> EditReviews.Last { .init(found: found, folder: desk.appendingPathComponent(place), date: moment, changes: changes, seconds: 125) }
        for (found, titles, words) in [(EditReviews.Last.Found.footage, ["Open Last Picks", "Edit from Scratch", "Cancel"], "You looked over the picks for these clips on "), (.made, ["Open Last Picks", "Edit This Project", "Cancel"], "This project was made from picks that are still here: 3 changes, 2:05 long."),
                                       (.clips, ["Edit", "Open Those Picks", "Cancel"], "with these clips in them: 3 changes, 2:05 long."), (.project, ["Edit", "Open Those Picks", "Cancel"], "for other clips of this project: 3 changes, 2:05 long.")] {
            var own = subject
            own.picks = [picks(found)]
            let last = EditDialog.Screen(.tech, own, EditOptions(mind: .claude), minds: [.claude, .own], message: nil), isFirst = titles[0] == "Open Last Picks"
            expect(last.alert.buttons.map(\.title) == titles && last.alert.informativeText.contains(words) && last.alert.informativeText.contains("The selection: 1 clip"), "\(found): \(last.alert.buttons.map(\.title)) \(last.alert.informativeText)")
            expect(last.again == (isFirst ? .alertFirstButtonReturn : .alertSecondButtonReturn) && last.edit == (isFirst ? .alertSecondButtonReturn : .alertFirstButtonReturn), "what each button means")
            expect(last.picks.numberOfItems == 0 && last.read(EditOptions(), opens: true).0.opens == own.picks[0].folder && last.read(EditOptions()).0.opens == nil, "the only one there is")
            // Nobody can be asked: the picks can still be opened.
            let alone = EditDialog.Screen(.vlog, own, EditOptions(), minds: [], message: nil)
            expect(alone.alert.buttons.map(\.isEnabled) == titles.map { !$0.hasPrefix("Edit") }, "with nobody to ask: \(alone.alert.buttons.map(\.isEnabled))")
            // What is only for a new cut says so.
            expect(last.opening.title.hasSuffix("(new cut)") && labels(last).contains("Note about this video, for a new cut:") && !screen.opening.title.contains("new cut") && labels(screen).contains("Note about this video:"), "what is for a new cut: \(labels(last))")
            // A file of the footage is not there: no new cut, whatever the picks are of, and nothing that is only for one.
            let without = EditDialog.Screen(.tech, own.with { $0.missing = "the file of IMG_2" }, EditOptions(mind: .own, note: "Keep the test"), minds: [], last: .init(mind: .codex), standings: out, message: nil)
            expect(without.alert.buttons.map(\.title) == ["Open Last Picks", titles[isFirst ? 1 : 0], "Cancel"] && without.alert.buttons.map(\.isEnabled) == [true, false, true], "without a file: \(without.alert.buttons.map(\.title))")
            expect(without.alert.informativeText.contains(words) && without.alert.informativeText.hasSuffix("Could not find the file of IMG_2, so there can be no new cut of this selection. The picks can still be opened."), "what is wrong: \(without.alert.informativeText)")
            expect([without.popup, without.opening, without.note].allSatisfy { !$0.isEnabled } && [without.balance, without.leave, without.review].allSatisfy(\.isEnabled) && !labels(without).contains { $0.contains("sign in") || $0.contains("install") }, "what there is to choose: \(labels(without))")
            expect(without.again == .alertFirstButtonReturn && without.edit == .alertSecondButtonReturn && without.read(EditOptions(), opens: true).0.opens == own.picks[0].folder && without.read(EditOptions(), opens: true).1 == nil, "and they are opened")
            // Return is for what the window offers first. Whoever types a wish or chooses somebody else wants a new cut, and gets it with Return.
            func returns(_ screen: EditDialog.Screen) -> String { screen.alert.buttons.filter { $0.keyEquivalent == "\r" }.map(\.title).joined(separator: ", ") }
            func type(_ text: String, _ screen: EditDialog.Screen) { screen.note.stringValue = text; screen.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: screen.note)) }
            let new = titles[isFirst ? 1 : 0]
            for own in [EditOptions(mind: .claude), EditOptions(mind: .own)] {
                let fresh = EditDialog.Screen(.tech, subject.with { $0.picks = [picks(found)] }, own, minds: [.claude, .own], models: { _ in [] }, message: nil)
                expect(returns(fresh) == titles[0], "\(found), Return at the beginning: \(returns(fresh))")
                fresh.popup.selectItem(at: own.mind == .own ? 0 : 1)
                fresh.popup.sendAction(fresh.popup.action, to: fresh.popup.target)
                expect(returns(fresh) == new, "\(found), somebody else is to decide: \(returns(fresh))")
                fresh.popup.selectItem(at: own.mind == .own ? 1 : 0)
                fresh.popup.sendAction(fresh.popup.action, to: fresh.popup.target)
                expect(returns(fresh) == titles[0], "\(found), the same after all: \(returns(fresh))")
            }
            // Another effort or another model of the same one means a new cut just the same.
            let longer = EditDialog.Screen(.tech, own, EditOptions(mind: .claude), minds: [.claude, .own], standings: [:], message: nil)
            set("Max", longer)
            expect(returns(longer) == new, "\(found), with more effort: \(returns(longer))")
            set("High", longer)
            choose("Claude Fable 5.2", longer)
            expect(returns(longer) == new, "\(found), with another model: \(returns(longer))")
            choose("Claude (default model)", longer)
            expect(returns(longer) == titles[0], "\(found), as it was after all: \(returns(longer))")
            // Whoever had somebody sign in for this wants a new cut by them, also when they were to decide anyway.
            for (mind, button) in [(EditJudge.Mind.claude, new), (.codex, titles[0])] {
                let after = EditDialog.Screen(.tech, own.with { $0.before = EditOptions(mind: mind, errand: .signIn) }, EditOptions(mind: .claude), minds: [.claude, .own], standings: [:], message: nil)
                expect(returns(after) == button, "\(found), after a sign-in to \(mind): \(returns(after))")
            }
            type(" ", last)
            expect(returns(last) == titles[0] && last.read(EditOptions(), opens: true).1 == nil, "a space is no wish: \(returns(last))")
            type("Keep the test", last)
            expect(returns(last) == new, "\(found), with a note: \(returns(last))")
            let (kept, why) = last.read(EditOptions(), opens: true)
            expect(why == "A note is for a new cut, and these picks are there already. Choose \(new) to have it followed, or clear it to open the picks." && kept.note == "Keep the test", "a note is not lost over the picks: \(why ?? "nothing")")
            let told = EditDialog.Screen(.tech, own, kept, minds: [.claude, .own], message: why)
            expect(told.alert.informativeText.hasPrefix(why ?? "-") && told.note.stringValue == "Keep the test" && told.alert.window.initialFirstResponder === told.note && returns(told) == new, "asked once more, at the note: \(returns(told))")
            expect(last.read(EditOptions()).1 == nil, "and a new cut takes it")
            // Somebody else is to decide, and a level was wrong: the window that comes up once more still knows that this means a new cut.
            for (mind, button) in [(EditJudge.Mind.own, new), (.claude, titles[0])] {
                let twice = EditDialog.Screen(.tech, own, EditOptions(mind: mind), minds: [.claude, .own], offered: .init(mind: .claude), message: "The speech level cannot be more than 8 dB under the limiter.")
                expect(returns(twice) == button, "\(found), once more with \(mind): \(returns(twice))")
            }
            // The rules on this Mac read no note, so there is none for them.
            let local = EditDialog.Screen(.tech, own, EditOptions(mind: .own, note: "Keep the test"), minds: [.claude, .own], message: nil)
            expect(returns(local) == titles[0] && local.read(EditOptions(), opens: true).1 == nil, "a note nobody reads: \(returns(local))")
            type("", last)
            expect(returns(last) == titles[0] && last.read(EditOptions(), opens: true).1 == nil, "cleared: \(returns(last))")
        }
        // The levels start afresh with every job, and a job whose picks are there goes on with its own.
        for (found, speech) in [(EditReviews.Last.Found.footage, -7.5), (.made, -7.5), (.clips, -5.5), (.project, -5.5)] {
            var kept = picks(found)
            kept.levels = BalanceLevels(speech: -7.5, limit: -3)
            let levels = EditOptions.remembered(.tech, minds: all, picks: kept, in: defaults).levels
            expect(levels == (speech == -5.5 ? BalanceLevels() : BalanceLevels(speech: -7.5, limit: -3)), "\(found): \(levels)")
        }
        expect(remembered(.tech, all).levels == BalanceLevels() && BalanceLevels().speech == -5.5 && BalanceLevels().limit == -4, "a new job")
        // Several of the same clips: which one is there to choose, the last one first.
        var several = subject
        several.picks = [picks(.footage), picks(.footage, "two", changes: 0), picks(.footage, "three", changes: 1)]
        let some = EditDialog.Screen(.tech, several, EditOptions(), minds: [.claude], message: nil)
        expect(some.picks.itemTitles.count == 3 && some.picks.itemTitles[0].hasSuffix(", 2:05 long, 3 changes") && some.picks.itemTitles[1].hasSuffix(", 2:05 long, as it was picked") && some.picks.itemTitles[2].hasSuffix(", 1 change") && some.picks.indexOfSelectedItem == 0, "which ones: \(some.picks.itemTitles)")
        some.picks.selectItem(at: 2)
        let (third, _) = some.read(EditOptions(), opens: true)
        expect(third.opens?.lastPathComponent == "three" && EditDialog.Screen(.tech, several, third, minds: [.claude], message: "x").picks.indexOfSelectedItem == 2, "the third: \(third.opens?.lastPathComponent ?? "none")")
        let plain = EditDialog.Screen(.tech, subject, EditOptions(), minds: [.claude], message: nil)
        expect(plain.alert.buttons.map(\.title) == ["Edit", "Cancel"] && plain.again == nil && plain.edit == .alertFirstButtonReturn && plain.picks.numberOfItems == 0, "without any")
        expect(EditDialog.describe(picks(.footage, changes: 0)).contains("are still here: 2:05 long. Opening them again needs no listening and asks nobody."), "nothing changed")
        // The open project was made of them, and they were changed after that: which version is which.
        var (then, stuck) = (picks(.made, "four", changes: 2), picks(.footage, "five"))
        then.state = then.folder.appendingPathComponent("made-1.json")
        several.picks = [then, picks(.made, "four", changes: 5)]
        let versions = EditDialog.Screen(.tech, several, EditOptions(), minds: [.claude], message: nil)
        expect(versions.picks.itemTitles.count == 2 && versions.picks.itemTitles[0] == "As in this project, 2:05 long, 2 changes" && versions.picks.itemTitles[1].hasSuffix(", 2:05 long, 5 changes"), "two versions: \(versions.picks.itemTitles)")
        expect(versions.read(EditOptions(), opens: true).0.opens == then.state, "the one the project was made of")
        versions.picks.selectItem(at: 1)
        expect(versions.read(EditOptions(), opens: true).0.opens == then.folder, "or what became of it")
        stuck.isStuck = true
        expect(EditDialog.describe(stuck).hasSuffix("closed by itself twice. This time the project is made from them as they are, without it: 3 changes, 2:05 long."), "a window that does not last: \(EditDialog.describe(stuck))")

        // An evening on which Claude Code is signed out does not change who decides from then on.
        let evening = Memory(), signedOut = [Mind.claude: lacking(.claude, .sign(app: nil)), .codex: lacking(.codex, .sign(app: nil))], fine = [Mind.claude: EditJudge.Standing(tool: tool), .codex: EditJudge.Standing(tool: tool)]
        func stands(_ offered: Mind, _ standings: [Mind: EditJudge.Standing], _ model: String? = nil) -> Bool { EditOptions.isStandIn(.init(mind: offered, model: model), .tech, standings: standings, in: evening) }
        expect(!stands(.claude, fine) && stands(.own, signedOut) && !stands(.own, [:]) && stands(.codex, [.claude: lacking(.claude, .update), .codex: EditJudge.Standing(tool: tool)]), "the first time: who only stands in for somebody")
        EditOptions(mind: .claude).remember(.tech, in: evening)
        expect(!stands(.claude, fine) && stands(.own, signedOut), "after a cut by Claude")
        EditOptions(mind: .own, opening: false).remember(.tech, mind: false, in: evening)
        expect(EditOptions.last(.tech, in: evening) == .init(mind: .claude) && !EditOptions.remembered(.tech, minds: all, in: evening).opening, "what else was chosen that evening stays, and Claude decides again")
        // Another effort for somebody who only stands in is no choice, and another model or another tool is one. So is having one sign in, when
        // that is the one who decides then. Opening picks that are there says nothing about who decides.
        func isChosen(_ options: EditOptions, over offered: Agent, after before: EditOptions? = nil) -> Bool { options.isChosen(over: offered, before: before, .tech, standings: signedOut, in: evening) }
        let standIn = Agent(mind: .codex), other = EditOptions(mind: .codex, effort: .low)
        expect(!isChosen(other, over: standIn) && isChosen(EditOptions(mind: .codex, model: "lamp-2"), over: standIn) && isChosen(EditOptions(mind: .own), over: standIn) && isChosen(EditOptions(mind: .claude), over: .init(mind: .claude)), "what counts as a choice")
        expect(isChosen(other, over: standIn, after: EditOptions(mind: .codex, errand: .signIn)) && !isChosen(other, over: standIn, after: EditOptions(mind: .claude, errand: .signIn)) && !isChosen(EditOptions(mind: .own, opens: desk), over: standIn), "and after a sign-in, or with picks")
        // It takes itself to be signed in, and that sign-in was no use. The choice of the evening before stays.
        let stillOut = signedOut.merging([.codex: .init(tool: tool, lacked: .signIn)]) { $1 }
        expect(!other.isChosen(over: standIn, before: EditOptions(mind: .codex, errand: .signIn), .tech, standings: stillOut, in: evening), "a sign-in that was no use")
        // The same goes for the model and the effort. Whoever steps in thinks for as long as usual: the long think was wished from the other one.
        EditOptions(mind: .claude, model: opus.model, effort: .max).remember(.tech, in: evening)
        func offered(_ minds: [Mind], _ version: String?) -> Agent { EditOptions.remembered(.tech, minds: minds, standings: [.claude: .init(tool: tool, version: version)], in: evening).agent }
        expect(offered(all, "2.1.358") == opus && offered(all, nil) == opus && offered([.codex, .own], nil) == .init(mind: .codex), "the model of the last time: \(offered(all, "2.1.358").signature), \(offered([.codex, .own], nil).signature)")
        expect(offered(all, "2.1.329") == .init(mind: .claude, effort: .max) && stands(.claude, before) && !stands(.claude, before, opus.model), "on a Claude Code that is too old for it: \(offered(all, "2.1.329").signature)")
        EditOptions(mind: .own).remember(.tech, in: evening)
        expect(EditOptions.last(.tech, in: evening) == .init(mind: .own, effort: .max) && evening.string(forKey: "edit.tech.model") == opus.model, "the rules on this Mac have neither, and wipe neither out")
        EditOptions(mind: .codex).remember(.tech, in: evening)
        expect(EditOptions.last(.tech, in: evening) == .init(mind: .codex), "somebody else without a wish: \(String(describing: EditOptions.last(.tech, in: evening)))")
        // What 3.5.0 kept with its picks knows of neither.
        let old = #"{"mind":"claude","opening":true,"balance":true,"levels":{"speech":-6,"limit":-4},"leaveCuts":false,"captions":false,"review":true,"note":"Keep the test"}"#
        expect((try? JSONDecoder().decode(EditOptions.self, from: Data(old.utf8))) == EditOptions(mind: .claude, levels: .init(speech: -6), note: "Keep the test"), "choices from before there were models")
        let newer = EditOptions(mind: .claude, model: opus.model, effort: .max)
        expect((try? JSONDecoder().decode(EditOptions.self, from: JSONEncoder().encode(newer))) == newer && newer.agent == opus && EditOptions(mind: .own, model: opus.model).agent == .init(mind: .own), "and those from now on")

        // Which of the models. One the tool is too old for can be chosen too: that brings it up to date.
        let two = [EditJudge.Model(id: "lamp-1", name: "LAMP-1"), .init(id: "lamp-2", name: "LAMP-2", efforts: [.low, .medium, .high])]
        func models(_ mind: Mind) -> [EditJudge.Model] { mind == .codex ? two : EditJudge.models(mind) }
        let whole = EditDialog.Screen(.tech, subject, newer, minds: all, last: opus, standings: [.claude: .init(tool: tool, version: "2.1.358"), .codex: .init(tool: tool, version: "0.171.0")], models: models, message: nil)
        expect(entries(whole) == ["Claude (default model)", "Claude Fable 5.2", "Claude Opus 5.6", "Claude Sonnet 5.6", "Claude Haiku 5.5", "-", "ChatGPT (default model)", "LAMP-1", "LAMP-2", "-", "This Mac only"], "who there is: \(entries(whole))")
        expect(whole.popup.titleOfSelectedItem == "Claude Opus 5.6" && whole.efforts.itemTitles == ["Low", "Medium", "High", "Extra High", "Max"] && whole.efforts.titleOfSelectedItem == "Max" && whole.read(EditOptions()).0 == newer, "what was chosen the last time: \(whole.read(EditOptions()).0)")
        expect(whole.popup.accessibilityHelp()?.hasSuffix("Max effort takes about 8 minutes longer and uses more of your plan.") == true && whole.efforts.accessibilityLabel() == "Effort", "what it costs: \(whole.popup.accessibilityHelp() ?? "nothing")")
        let tall = whole.alert.accessoryView?.fittingSize.height
        choose("LAMP-2", whole)
        expect(whole.efforts.itemArray.map(\.isEnabled) == [true, true, true, false, false] && whole.read(EditOptions()).0.agent == .init(mind: .codex, model: "lamp-2"), "one that cannot think for that long: \(whole.read(EditOptions()).0.agent)")
        choose("Claude Opus 5.6", whole)
        expect(whole.read(EditOptions()).0 == newer, "a look at somebody else changes nothing: \(whole.read(EditOptions()).0)")
        choose("LAMP-1", whole)
        set("Extra High", whole)
        expect(whole.read(EditOptions()).0 == EditOptions(mind: .codex, model: "lamp-1", effort: .xhigh) && whole.popup.accessibilityHelp()?.contains("Extra High effort takes about 1 minute longer") == true, "another one: \(whole.read(EditOptions()).0)")
        choose("This Mac only", whole)
        expect(whole.efforts.isHidden && whole.read(EditOptions()).0.agent == .init(mind: .own) && whole.alert.accessoryView?.fittingSize.height == tall, "the rules on this Mac do not think, and nothing jumps: \(whole.read(EditOptions()).0.agent)")
        choose("Claude (default model)", whole)
        expect(!whole.efforts.isHidden && whole.read(EditOptions()).0.agent == .init(mind: .claude, effort: .xhigh), "and back: \(whole.read(EditOptions()).0.agent)")
        // The other way round: less than a model can do. It shows the least it has, and what was wished for is there again.
        let quick = EditDialog.Screen(.tech, subject, EditOptions(mind: .claude, effort: .low), minds: all, last: opus, standings: [:], models: { $0 == .codex ? [.init(id: "lamp-3", name: "LAMP-3", since: "0.180.0", efforts: [.high, .xhigh])] : EditJudge.models($0) }, message: nil)
        choose("ChatGPT (default model)", quick)
        let least = quick.read(EditOptions()).0.agent
        choose("Claude (default model)", quick)
        expect(least == .init(mind: .codex) && quick.read(EditOptions()).0.agent == .init(mind: .claude, effort: .low), "less than it can: \(least) \(quick.read(EditOptions()).0.agent)")
        // One that a newer Codex has put in the list. Nothing here can bring Codex up to date, so it is only shown.
        let late = EditDialog.Screen(.tech, subject, EditOptions(mind: .codex), minds: [.codex, .own], standings: [.codex: .init(tool: tool, version: "0.171.0")], models: { $0 == .codex ? [.init(id: "lamp-1", name: "LAMP-1"), .init(id: "lamp-3", name: "LAMP-3", since: "0.180.0")] : [] }, message: nil)
        expect(entries(late) == ["ChatGPT (default model)", "LAMP-1", "(LAMP-3, needs a newer Codex)", "-", "This Mac only"], "one this Codex does not know: \(entries(late))")
        let byHand = EditDialog.Screen(.tech, subject, EditOptions(mind: .codex, model: "lamp-0"), minds: [.codex, .own], models: models, message: nil)
        expect(entries(byHand) == ["ChatGPT (default model)", "LAMP-1", "LAMP-2", "lamp-0", "-", "This Mac only"] && byHand.read(EditOptions()).0.agent == .init(mind: .codex, model: "lamp-0"), "one that is in no list: \(entries(byHand))")
        let ultra = EditDialog.Screen(.tech, subject, EditOptions(mind: .codex, model: "lamp-0"), minds: all, standings: [:], models: {
            $0 == .codex ? [.init(id: "gpt-6.3-astra", name: "Astra", efforts: [.high, .ultra])] : EditJudge.models($0)
        }, message: nil)
        expect(!ultra.efforts.itemTitles.contains("Ultra"), "an unlisted model does not inherit Ultra from the first model")
        choose("Astra", ultra)
        set("Ultra", ultra)
        expect(ultra.read(EditOptions()).0.agent == .init(mind: .codex, model: "gpt-6.3-astra", effort: .ultra), "explicit Ultra on a listed model")
        choose("ChatGPT (default model)", ultra)
        expect(!ultra.efforts.itemTitles.contains("Ultra") && ultra.efforts.titleOfSelectedItem == "High", "Ultra requires an explicit model")
        choose("Claude Opus 5.6", ultra)
        expect(!ultra.efforts.itemTitles.contains("Ultra") && ultra.read(EditOptions()).0.agent == opus, "switching to Claude offers at most Max")
        choose("Astra", ultra)
        expect(ultra.efforts.titleOfSelectedItem == "Ultra", "the editor's wish comes back")

        // Somebody has to sign in, or a tool to be brought up to date. The window closes for that, which only one that is shown can do.
        let mixed = EditDialog.Screen(.tech, subject, EditOptions(mind: .claude, effort: .low), minds: all, last: opus, standings: before, models: models, message: nil)
        expect(entries(mixed).prefix(5) == ["Claude (default model)", "Claude Fable 5.2", "Claude Opus 5.6, update first…", "Claude Sonnet 5.6, update first…", "Claude Haiku 5.5"] && mixed.helps.map(\.title) == ["Update Claude Code…"], "too old for some: \(entries(mixed)) \(mixed.helps.map(\.title))")
        choose("Claude Sonnet 5.6, update first…", mixed)
        expect(mixed.read(EditOptions()).0 == EditOptions(mind: .claude, model: "claude-sonnet-5-6", effort: .low, errand: .update, former: .init(mind: .claude, effort: .low)), "chosen in the menu: \(mixed.read(EditOptions()).0)")
        mixed.helps[0].performClick(nil)
        expect(mixed.read(EditOptions()).0 == EditOptions(mind: .claude, model: opus.model, effort: .max, errand: .update, former: .init(mind: .claude, effort: .low)), "and with the button, as the last time: \(mixed.read(EditOptions()).0)")
        let away = EditDialog.Screen(.tech, subject, EditOptions(mind: .codex), minds: [.codex, .own], last: opus, standings: [.claude: lacking(.claude, .sign(app: nil)), .codex: .init(tool: tool)], models: { _ in [] }, message: nil)
        expect(entries(away) == ["ChatGPT (Codex)", "This Mac only", "Sign in to Claude…"] && away.helps.map(\.title) == ["Sign in to Claude…"] && away.read(EditOptions()).0 == EditOptions(mind: .codex), "signed out: \(entries(away))")
        away.note.stringValue = "Keep the test"
        choose("Sign in to Claude…", away)
        expect(away.read(EditOptions()).0 == EditOptions(mind: .claude, model: opus.model, effort: .max, note: "Keep the test", errand: .signIn, former: .init(mind: .codex)), "with what was chosen the last time, and what was typed: \(away.read(EditOptions()).0)")
        // An effort that was set by hand goes along with either, though the menu is that of a stand-in.
        for way in ["the button", "the menu"] {
            let quick = EditDialog.Screen(.tech, subject, EditOptions(mind: .codex), minds: [.codex, .own], last: opus, standings: [.claude: lacking(.claude, .sign(app: nil)), .codex: .init(tool: tool)], models: { _ in [] }, message: nil)
            set("Low", quick)
            if way == "the button" { quick.helps[0].performClick(nil) } else { choose("Sign in to Claude…", quick) }
            expect(quick.read(EditOptions()).0 == EditOptions(mind: .claude, model: opus.model, effort: .low, errand: .signIn, former: .init(mind: .codex, effort: .low)), "by hand, and then \(way): \(quick.read(EditOptions()).0)")
        }
        let shorter = EditDialog.Screen(.tech, subject, EditOptions(mind: .claude, effort: .max), minds: all, last: opus, standings: before, models: models, message: nil)
        set("High", shorter)
        shorter.helps[0].performClick(nil)
        expect(shorter.read(EditOptions()).0.agent == .init(mind: .claude, model: opus.model) && shorter.read(EditOptions()).0.errand == .update, "less effort, and then the update: \(shorter.read(EditOptions()).0)")
        // Its sign-in has run out, and another of its models was chosen before the button was pressed. That one is meant. When nothing was
        // touched, it is the one of the last time, also when it has to be brought up to date for it.
        for (version, chosen, wanted) in [("2.1.358", "Claude Haiku 5.5", "claude-haiku-5-5"), ("2.1.358", nil, "claude-opus-5-6"), ("2.1.329", nil, "claude-opus-5-6"), ("2.1.329", "Claude Haiku 5.5", "claude-haiku-5-5")] as [(String, String?, String)] {
            let standings = [Mind.claude: EditJudge.Standing(tool: tool, version: version, lacked: .signIn)], isKnown = EditJudge.has(opus.model!, .claude, standings)
            let ran = EditDialog.Screen(.tech, subject, EditOptions(mind: .claude, model: isKnown ? opus.model : nil, effort: .max), minds: all, last: opus, standings: standings, models: models, message: nil)
            if let chosen { choose(chosen, ran); set("Low", ran) }
            ran.helps[0].performClick(nil)
            expect(ran.read(EditOptions()).0.agent == .init(mind: .claude, model: wanted, effort: chosen == nil ? .max : .low) && ran.read(EditOptions()).0.errand == .signIn, "\(version), \(chosen ?? "nothing touched"): \(ran.read(EditOptions()).0)")
        }
        // It is up again after that, and somebody has chosen another model since. The button goes for that one, and not for what it was before.
        let twice = EditDialog.Screen(.tech, subject.with { $0.before = EditOptions(mind: .claude, model: opus.model, effort: .max, errand: .signIn) }, EditOptions(mind: .claude, model: opus.model, effort: .max), minds: all, last: .init(mind: .codex), standings: [.claude: .init(tool: tool, version: "2.1.358", lacked: .signIn)], models: models, message: nil)
        choose("Claude Haiku 5.5", twice)
        set("Low", twice)
        twice.helps[0].performClick(nil)
        expect(twice.read(EditOptions()).0.agent == .init(mind: .claude, model: "claude-haiku-5-5", effort: .low), "chosen by hand in the second window: \(twice.read(EditOptions()).0)")
        // A sign-in to the one that was no use does not change what the other is for.
        let lost = EditDialog.Screen(.tech, subject.with { $0.before = EditOptions(mind: .codex, model: "lamp-2", errand: .signIn) }, EditOptions(mind: .own), minds: [.own], last: opus, standings: [.claude: lacking(.claude, .sign(app: nil)), .codex: lacking(.codex, .sign(app: nil))], models: models, message: nil)
        expect(lost.helps.map(\.title) == ["Sign in to Claude…", "Sign in to ChatGPT…"], "both can sign in: \(lost.helps.map(\.title))")
        for (index, wanted) in [opus, Agent(mind: .codex, model: "lamp-2")].enumerated() {
            lost.helps[index].performClick(nil)
            expect(lost.read(EditOptions()).0.agent == wanted, "each for its own: \(lost.read(EditOptions()).0)")
        }
        // The window that comes back when that was no use goes on offering it for the same one, whatever decided the last time.
        let again = EditDialog.Screen(.tech, subject.with { $0.before = EditOptions(mind: .claude, model: "claude-sonnet-5-6", effort: .low, errand: .update) }, EditOptions(mind: .claude), minds: all, standings: before, models: models, message: nil)
        expect(again.helps.map(\.title) == ["Update Claude Code…"] && labels(again).contains("Claude Code is too old for Claude Sonnet 5.6."), "once more for the same: \(labels(again))")
        again.helps[0].performClick(nil)
        expect(again.read(EditOptions()).0.agent == .init(mind: .claude, model: "claude-sonnet-5-6", effort: .low), "and with its effort: \(again.read(EditOptions()).0)")
        // Whoever has just had one of them sign in does not hear about the other one, which nobody has asked for.
        let one = EditDialog.Screen(.tech, subject.with { $0.before = EditOptions(mind: .claude, errand: .signIn) }, EditOptions(mind: .claude), minds: all, last: .init(mind: .own), standings: [.claude: .init(tool: tool, version: "2.1.358"), .codex: .init(tool: tool, lacked: .signIn)], models: models, message: nil)
        expect(one.helps.isEmpty && !labels(one).contains { $0.contains("the last time") }, "nothing about the other one: \(labels(one))")
        // An Edit Vlog with nobody to ask yet: there is no cut to begin, and the way to it is there.
        let nobody = EditDialog.Screen(.vlog, subject, EditOptions(), minds: [], standings: [.claude: lacking(.claude, .sign(app: nil)), .codex: lacking(.codex, .sign(app: "ChatGPT"))], message: nil)
        expect(entries(nobody) == ["(Nobody yet)", "Sign in to Claude…", "(ChatGPT (Codex), not signed in)"] && nobody.popup.isEnabled && nobody.alert.buttons.map(\.isEnabled) == [false, true] && nobody.helps.map(\.title) == ["Sign in to Claude…"], "with nobody to ask: \(entries(nobody)) \(nobody.alert.buttons.map(\.isEnabled))")
        expect(labels(nobody).contains("Edit Vlog goes by what was said, and Claude or ChatGPT has to judge that. Sound and picture stay on this Mac.") && nobody.read(EditOptions()).0.errand == nil, "and says why: \(labels(nobody))")
        nobody.helps[0].performClick(nil)
        expect(nobody.read(EditOptions()).0.agent == .init(mind: .claude) && nobody.read(EditOptions()).0.errand == .signIn, "the way to it: \(nobody.read(EditOptions()).0)")
        // Back again: with whom it was for when that has worked, without the model when only that one is not to be had, or as it was before.
        let gone = EditOptions(mind: .claude, model: opus.model, effort: .max, opening: false, note: "Keep the test", errand: .signIn)
        func back(_ minds: [Mind], _ version: String) -> EditOptions { gone.back(.init(mind: .codex), minds: minds, standings: [.claude: .init(tool: tool, version: version)]) }
        expect(back(all, "2.1.358") == EditOptions(mind: .claude, model: opus.model, effort: .max, opening: false, note: "Keep the test") && back(all, "2.1.329") == EditOptions(mind: .claude, effort: .max, opening: false, note: "Keep the test")
            && back([.codex, .own], "2.1.329") == EditOptions(mind: .codex, opening: false, note: "Keep the test"), "back again: \(back(all, "2.1.358")) \(back(all, "2.1.329")) \(back([.codex, .own], "2.1.329"))")
        // Or whoever was chosen before, when that one can be asked.
        let mini = Agent(mind: .codex, model: "lamp-2", effort: .xhigh), haiku = Agent(mind: .claude, model: "claude-haiku-5-5", effort: .low)
        for (former, minds, version, wanted) in [(mini, all, "2.1.329", .init(mind: .claude, effort: .max)), (haiku, all, "2.1.329", haiku), (haiku, [.codex, .own], "2.1.329", .init(mind: .codex)), (mini, all, "2.1.358", opus)] as [(Agent, [Mind], String, Agent)] {
            var gone = gone
            gone.former = former
            let options = gone.back(.init(mind: .codex), minds: minds, standings: [.claude: .init(tool: tool, version: version)])
            expect(options.agent == wanted && options.former == nil && options.errand == nil, "back to \(former.signature) with \(version): \(options)")
        }
        // It takes itself to be signed in, before and after, and nobody has approved anything: it is whoever was chosen before. Unless that was
        // its own model, which stood in because it was too old, and it is not any more. And one that is signed in now and too old for the model
        // is still the one that was wanted, with its own model.
        let itself = Agent(mind: .claude, effort: .max)
        for (lacked, version, former, wanted) in [(.signIn, "2.1.358", mini, mini), (.signIn, "2.1.358", itself, opus), (.signIn, "2.1.329", itself, itself), (nil, "2.1.358", mini, opus), (nil, "2.1.329", mini, .init(mind: .claude, effort: .max)), (nil, "2.1.329", haiku, haiku)] as [(EditJudge.Errand?, String, Agent, Agent)] {
            var gone = gone
            gone.former = former
            let options = gone.back(.init(mind: .codex), minds: all, standings: [.claude: .init(tool: tool, version: version, lacked: lacked)])
            // The effort that was wished for goes along with whoever stays.
            expect(options.agent == wanted, "\(lacked.map { "\($0)" } ?? "nothing") missing on \(version), before that \(former.signature): \(options.agent.signature)")
        }
        // An update was only for that model. When it was no use, it is whoever was chosen before it.
        for (former, wanted) in [(mini, mini), (haiku, haiku), (Agent(mind: .claude, effort: .low), Agent(mind: .claude, effort: .low))] {
            var gone = gone
            (gone.errand, gone.former) = (.update, former)
            let options = gone.back(.init(mind: .codex), minds: all, standings: [.claude: .init(tool: tool, version: "2.1.329")])
            expect(options.agent == wanted, "no update, before that \(former.signature): \(options.agent.signature)")
        }
        // Which of the picks were to be opened is still chosen after it, and a new cut opens none.
        several.picks = [picks(.footage), picks(.footage, "two", changes: 0), picks(.footage, "three", changes: 1)]
        let third2 = EditDialog.Screen(.tech, several, EditOptions(mind: .codex), minds: [.codex, .own], last: opus, standings: [.claude: lacking(.claude, .sign(app: nil)), .codex: .init(tool: tool)], models: { _ in [] }, message: nil)
        third2.picks.selectItem(at: 2)
        choose("Sign in to Claude…", third2)
        let leaves = third2.read(EditOptions()).0, comes = EditDialog.Screen(.tech, several.with { $0.before = leaves }, leaves.back(.init(mind: .claude), minds: all, standings: [:]), minds: all, standings: [:], message: nil)
        expect(leaves.opens == several.picks[2].id && comes.picks.indexOfSelectedItem == 2 && comes.read(leaves).0.opens == nil && comes.read(leaves, opens: true).0.opens == several.picks[2].id, "the third of the picks: \(leaves.opens?.lastPathComponent ?? "none") \(comes.picks.indexOfSelectedItem)")
        // Its longest entry does not take the room of the words beside it.
        several.picks = [picks(.made, "four", changes: 0), picks(.footage, "five", changes: 0)]
        let wide = EditDialog.Screen(.tech, several, EditOptions(), minds: [.claude], message: nil)
        wide.alert.layout()
        func find(_ text: String, in view: NSView?) -> NSTextField? { (view as? NSTextField).flatMap { $0.stringValue == text ? $0 : nil } ?? view?.subviews.lazy.compactMap { find(text, in: $0) }.first }
        let words = find("Picks to open:", in: wide.alert.accessoryView)
        expect(wide.picks.itemTitles.last?.hasSuffix("a cut of this cut") == true && words.map { $0.frame.width >= $0.intrinsicContentSize.width - 1 } == true, "it is all there: \(words?.frame.width ?? 0) of \(words?.intrinsicContentSize.width ?? 0)")
        let told = EditDialog.Screen(.tech, subject.with { $0.remark = "Claude Code is still not signed in." }, EditOptions(mind: .codex), minds: [.codex, .own], message: nil)
        expect(told.alert.informativeText.hasPrefix("Claude Code is still not signed in.\n\nThe selection: 1 clip"), "and why it did not work: \(told.alert.informativeText)")

        screen.balance.performClick(nil)
        (options, problem) = screen.read(EditOptions())
        expect(!options.balance && problem == nil && !screen.speech.isEnabled && !screen.limit.isEnabled, "without balancing the levels do not matter")

        // Drawn at every size it can have. It is never wider than an alert is, and never higher than a small screen.
        subject.left = [("clip that is switched off", 12), ("clip with a speed change", 3), ("compound, multicam or synchronized clip", 2), ("connected clip", 57), ("still image", 21), ("title", 34)]
        (subject.clips, subject.seconds, subject.takes) = (400, 23_456, 5400)
        for style in EditStyle.allCases {
            for (minds, note, message) in [(all, "", nil), ([.claude, .codex], String(repeating: "Die ganze Unterhaltung behalten. ", count: 12), "The speech level cannot be more than 8 dB under the limiter."), ([.own], "", nil)] as [([Mind], String, String?)] {
                let picture = desk.appendingPathComponent("window.png")
                expect(EditDialog.picture(style, to: picture, subject: subject, options: EditOptions(mind: minds[0], note: note), minds: minds, standings: out, message: message), "a picture of the window")
                let size = NSImageRep(contentsOf: picture).map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? .zero
                expect((400...1100).contains(size.width) && size.height > size.width * 0.8 && size.height < size.width * 1.6, "its size: \(size)")
            }
        }
        subject.picks = several.picks
        expect(EditDialog.picture(.tech, to: desk.appendingPathComponent("several.png"), subject: subject, standings: out), "with several picks to open")
        expect(EditDialog.picture(.vlog, to: desk.appendingPathComponent("plain.png")), "and as the command line asks for it")
    }

    /// One that is being brought up to date while the window is up may not be there, or not start. The window does not say to install it.
    @MainActor static func updating() async {
        func labels(_ screen: EditDialog.Screen) -> [String] {
            func under(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(under) }
            return (screen.alert.accessoryView.map(under) ?? []).filter { $0.contains("Claude Code") && !$0.hasPrefix("What was said") }
        }
        let subject = EditDialog.Subject(name: "Lamps – Edit Tech", clips: 1, seconds: 61, isWhole: false, left: [], takes: 30), tool = desk.appendingPathComponent("claude"), opus = EditJudge.Agent(mind: .claude, model: "claude-opus-5-6")
        func window(_ kind: Kind?, _ minds: [Mind] = [.codex, .own]) -> (entry: String?, lines: [String]) {
            let screen = EditDialog.Screen(.tech, subject, EditOptions(mind: minds[0]), minds: minds, last: opus, standings: kind.map { [.claude: .init(tool: tool, version: "2.1.329", trouble: .init(mind: .claude, kind: $0))] } ?? [:], models: { _ in [] }, message: nil)
            return (screen.popup.itemArray.last.map { $0.isEnabled ? $0.title : "(\($0.title))" }, labels(screen))
        }
        let install = "To have one of them decide, install Claude Code or Codex and sign in."
        use(claude: claude("sleep 1.5"), codex: codex())
        let update = Task { try await EditJudge.run(.update, .claude) }
        let isOn = await comes { EditJudge.updating == .claude }
        let during = [window(.start), window(nil, [.own]), window(.update)]
        _ = try? await update.value
        let after = [window(.start), window(nil, [.own]), window(.update)]
        expect(isOn && EditJudge.updating == nil, "it did not come to its end")
        expect(during.map(\.entry) == ["(Claude, being updated)", "This Mac only", "Update Claude Code…"] && during.map(\.lines) == [[], [], ["Claude Code is too old for this."]], "during an update: \(during)")
        expect(after.map(\.entry) == ["(Claude, does not start)", "This Mac only", "Update Claude Code…"] && after.map(\.lines) == [["Claude Code could not be started. Install it again."], [install], ["Claude Code is too old for this."]], "and without one: \(after)")
        use(claude: claude(), codex: codex())
    }

    // MARK: The window, answered

    /// What is done in the windows that come up, one after the other.
    @MainActor static var turns = [(NSAlert) -> Void]()
    /// How many came up, and how many of them stayed open whatever was done.
    @MainActor static var windows = (shown: 0, stuck: 0)
    /// What the program wanted to be to the Mac, one after the other, and how often it had another one take the keyboard.
    @MainActor static var policies = [Int](), returns = 0
    /// Stands in for what the buttons of a window do.
    final class Presses: NSObject {
        var seen = [String]()
        @MainActor @objc func pressed(_ button: NSButton) { seen.append(button.title) }
    }

    /// Has every alert do what is next in `turns`. It is a real window in a real modal loop. But nobody sees it, and a program that may not be
    /// activated cannot take the keyboard with it.
    @MainActor static func answerWindows() {
        let stays: @convention(block) (AnyObject, Int) -> Bool = { _, policy in MainActor.assumeIsolated { policies.append(policy); return true } }
        class_getInstanceMethod(NSApplication.self, #selector(NSApplication.setActivationPolicy(_:))).map { _ = method_setImplementation($0, imp_implementationWithBlock(stays)) }
        let activates: @convention(block) (AnyObject, UInt) -> Bool = { _, _ in MainActor.assumeIsolated { returns += 1; return true } }
        class_getInstanceMethod(NSRunningApplication.self, #selector(NSRunningApplication.activate(options:))).map { _ = method_setImplementation($0, imp_implementationWithBlock(activates)) }
        guard let method = class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal)) else { return }
        typealias Run = @convention(c) (NSAlert, Selector) -> Int
        let real = unsafeBitCast(method_getImplementation(method), to: Run.self)
        let run: @convention(block) (NSAlert) -> Int = { alert in
            MainActor.assumeIsolated {
                windows.shown += 1
                (alert.window.alphaValue, alert.window.ignoresMouseEvents) = (0, true)
                let turn = turns.isEmpty ? { _ in } : turns.removeFirst()
                let act = Timer(timeInterval: 0.05, repeats: false) { _ in MainActor.assumeIsolated { turn(alert) } }
                let end = Timer(timeInterval: 4, repeats: false) { _ in MainActor.assumeIsolated { windows.stuck += 1; NSApp.stopModal(withCode: .abort) } }
                for timer in [act, end] { RunLoop.main.add(timer, forMode: .modalPanel) }
                defer { end.invalidate() }
                return real(alert, #selector(NSAlert.runModal))
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(run))
    }

    /// The question an edit begins with: what kind of video it is.
    @MainActor static func kind() {
        forget()
        func asked(_ turn: @escaping (NSAlert) -> Void, line: Int = #line) -> EditStyle? {
            (turns, windows, policies, returns) = ([turn], (0, 0), [], 0)
            let chosen = EditStyleDialog.ask()
            expect(windows.shown == 1 && windows.stuck == 0, "\(windows.shown) windows, and \(windows.stuck) that did not close", line: line)
            // It takes the keyboard for this one window, and Final Cut has it back after that, whatever the answer is.
            expect(policies == [NSApplication.ActivationPolicy.accessory, .prohibited].map(\.rawValue) && returns == (NSWorkspace.shared.frontmostApplication == nil ? 0 : 1), "what it was meanwhile: \(policies), and the keyboard went back \(returns) times", line: line)
            return chosen
        }
        /// Presses a key in a window that takes itself to have the keyboard.
        func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags = [], _ alert: NSAlert) {
            alert.window.becomeKey()
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: alert.window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0) else { return expect(false, "no key") }
            // The way the system does it: one with ⌘ is a command, and not for whatever has the keyboard.
            if modifiers.contains(.command) { _ = alert.window.performKeyEquivalent(with: event) } else { alert.window.sendEvent(event) }
        }
        /// From the top to the bottom.
        func order(_ alert: NSAlert) -> [String] { alert.buttons.sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }.map(\.title) }
        func find<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] { ((view as? T).map { [$0] } ?? []) + (view?.subviews.flatMap { find(type, in: $0) } ?? []) }

        // The first time Return is for Tech, and after that for the one that was chosen last. The buttons stay where they are.
        var seen = [String]()
        func look(_ alert: NSAlert) {
            alert.window.becomeKey()
            seen.append(([alert.messageText, order(alert).joined(separator: " ")] + alert.buttons.filter { $0.keyEquivalent == "\r" }.map(\.title)).joined(separator: " | "))
        }
        let question = "What type of video are you editing? | Tech Vlog Cancel | "
        expect(EditStyleDialog.last() == .tech && asked { look($0); key("\r", [], $0) } == .tech && seen == [question + "Tech"], "the first time: \(seen)")
        expect(asked { look($0); $0.buttons[1].performClick(nil) } == .vlog && EditStyleDialog.last() == .vlog, "Vlog, with the mouse")
        expect(asked { look($0); key("\r", [], $0) } == .vlog, "Vlog, with Return")
        // Only what was really chosen counts.
        for (way, turn) in [("the button", { $0.buttons[2].performClick(nil) }), ("Esc", { key("\u{1b}", [], $0) })] as [(String, (NSAlert) -> Void)] {
            expect(asked(turn) == nil && EditStyleDialog.last() == .vlog, "cancelled with \(way)")
        }
        expect(asked { look($0); $0.buttons[0].performClick(nil) } == .tech && EditStyleDialog.last() == .tech, "Tech, with the mouse")
        expect(asked { look($0); key("\r", [], $0) } == .tech && seen == [question + "Tech", question + "Tech", question + "Vlog", question + "Vlog", question + "Tech"], "from one to the next: \(seen)")

        // The arrows move Return from one to the other, and no further. The buttons stay where they are.
        let arrows = [("up", NSEvent.SpecialKey.upArrow), ("left", .leftArrow), ("down", .downArrow), ("right", .rightArrow)].map { ($0.0, String($0.1.unicodeScalar)) }
        for last in EditStyle.allCases {
            for (name, arrow) in arrows {
                UserDefaults.standard.set(last.rawValue, forKey: "edit.style")
                let goal: EditStyle = name == "up" || name == "left" ? .tech : .vlog
                seen = []
                expect(asked { alert in
                    for presses in 1...2 {
                        key(arrow, [.numericPad, .function], alert)
                        look(alert)
                        expect(seen.count == presses && seen.last == question + goal.name, "\(name) after \(last), \(presses) times: \(seen)")
                    }
                    key("\r", [], alert)
                } == goal && EditStyleDialog.last() == goal, "\(name) and Return after \(last)")
            }
            // There and back.
            UserDefaults.standard.set(last.rawValue, forKey: "edit.style")
            expect(asked { for arrow in [arrows[2], arrows[0], arrows[3], arrows[1]] { key(arrow.1, [.numericPad, .function], $0) }; key("\r", [], $0) } == .tech, "there and back after \(last)")
            // No letter does anything. V switches the selected clips off in Final Cut, and it would get one that is typed before the window is there.
            UserDefaults.standard.set(last.rawValue, forKey: "edit.style")
            expect(asked { alert in
                // What is pressed is written down here first. The window would only tell of the last one.
                let presses = Presses(), ends = alert.buttons.map { ($0.target, $0.action) }
                for button in alert.buttons { (button.target, button.action) = (presses, #selector(Presses.pressed)) }
                for letter in ["t", "v", "x", "c", "1", " "] { for modifier in [NSEvent.ModifierFlags(), .shift, .command, .option, .control] { key(letter, modifier, alert) } }
                for modifier in [NSEvent.ModifierFlags.shift, .command, .option, .control] { for (_, arrow) in arrows { key(arrow, [.numericPad, .function, modifier], alert) } }
                expect(presses.seen.isEmpty, "other keys after \(last) press \(presses.seen)")
                key("\r", [], alert)
                expect(presses.seen == [last.name], "Return after \(last) presses \(presses.seen)")
                for (button, end) in zip(alert.buttons, ends) { (button.target, button.action) = end }
                alert.buttons[2].performClick(nil)
            } == nil, "cancelled after \(last)")
        }
        UserDefaults.standard.set("travel", forKey: "edit.style")
        expect(EditStyleDialog.last() == .tech, "a kind there is not")

        // Each of the two is explained, on the screen and for VoiceOver, which does not read the lines when it comes to a button. No line is cut
        // off, and none is wider than the window.
        for last in EditStyle.allCases {
            let alert = EditStyleDialog.window(last), lines = find(NSTextField.self, in: alert.accessoryView)
            expect(lines.map(\.stringValue) == EditStyle.allCases.flatMap { [$0.name, EditStyleDialog.explain($0)] }, "what is said about them: \(lines.map(\.stringValue))")
            expect(alert.buttons.map { $0.accessibilityHelp() ?? "" }.prefix(2) == EditStyle.allCases.map(EditStyleDialog.explain)[...], "for VoiceOver: \(alert.buttons.map { $0.accessibilityHelp() ?? "nothing" })")
            expect(find(NSImageView.self, in: alert.accessoryView).map { $0.image?.isValid == true && $0.cell?.isAccessibilityElement() == false } == [true, true], "the pictures beside them")
            for line in lines {
                let needed = line.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: line.frame.width, height: 1000)) ?? .zero, place = line.convert(line.bounds, to: nil)
                expect(needed.height <= line.frame.height + 0.5 && place.minX >= 10 && place.maxX <= alert.window.frame.width - 10 && place.minY > alert.buttons[0].convert(alert.buttons[0].bounds, to: nil).maxY, "“\(line.stringValue)” needs \(needed) and has \(place)")
            }
        }
        let picture = desk.appendingPathComponent("question.png")
        expect(EditStyleDialog.picture(to: picture), "a picture of it")
        let size = NSImageRep(contentsOf: picture).map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? .zero
        expect((240...900).contains(size.width) && size.height > size.width && size.height < size.width * 2, "its size: \(size)")
        forget()
    }

    /// `EditDialog.ask` from beginning to end: the ways out of the window, how it comes back, and what is kept of it.
    @MainActor static func asking() async {
        let opus = EditJudge.Agent(mind: .claude, model: "claude-opus-5-6", effort: .max), last = EditReviews.Last(found: .footage, folder: desk.appendingPathComponent("one"), date: Date(timeIntervalSince1970: 1_800_000_000), changes: 3, seconds: 125)
        func find<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] { ((view as? T).map { [$0] } ?? []) + (view?.subviews.flatMap { find(type, in: $0) } ?? []) }
        func pick(_ title: String, _ alert: NSAlert, line: Int = #line) {
            guard let menu = find(NSPopUpButton.self, in: alert.accessoryView).first(where: { $0.itemTitles.contains(title) }) else { return expect(false, "nothing to choose is called “\(title)”", line: line) }
            menu.selectItem(withTitle: title)
            menu.sendAction(menu.action, to: menu.target)
        }
        func press(_ title: String, _ alert: NSAlert, line: Int = #line) {
            guard let button = (alert.buttons + find(NSButton.self, in: alert.accessoryView).filter { !($0 is NSPopUpButton) }).first(where: { $0.title == title && $0.isEnabled }) else { return expect(false, "there is no button “\(title)”", line: line) }
            button.performClick(nil)
        }
        func type(_ text: String, _ name: String, _ alert: NSAlert) { find(NSTextField.self, in: alert.accessoryView).first { $0.accessibilityLabel() == name }?.stringValue = text }
        /// Asks, with these two signed in or not.
        func ask(claude isClaudeIn: Bool, codex isCodexIn: Bool, after before: EditOptions? = nil, picks: [EditReviews.Last] = [], line: Int = #line, _ turns: ((NSAlert) -> Void)...) async -> EditOptions? {
            use(claude: claude(version: "2.1.358", signedIn: "{\"loggedIn\": \(isClaudeIn)}"), codex: codex(signedIn: isCodexIn ? "Logged in using ChatGPT" : "Not logged in"))
            let minds = await EditJudge.ready(within: 40)
            var subject = EditDialog.Subject(name: "Lamps – Edit Tech", clips: 1, seconds: 61, isWhole: false, left: [], takes: 30)
            (subject.before, subject.picks) = (before, picks)
            (Self.turns, windows) = (turns, (0, 0))
            let options = EditDialog.ask(.tech, subject, minds: minds)
            expect(windows.shown == turns.count && windows.stuck == 0, "\(windows.shown) windows of \(turns.count), and \(windows.stuck) that did not close", line: line)
            return options
        }
        func kept() -> EditJudge.Agent? { EditOptions.last(.tech) }

        // Claude is signed out for an evening. ChatGPT steps in, with another effort too, and Claude is still the one who decides after that.
        forget()
        EditOptions(mind: .claude, model: opus.model, effort: .max).remember(.tech)
        var options = await ask(claude: false, codex: true, { pick("Low", $0); press("Edit", $0) })
        expect(options == EditOptions(mind: .codex, effort: .low) && kept() == opus, "somebody steps in: \(String(describing: options)) \(kept()?.signature ?? "nobody")")
        options = await ask(claude: false, codex: true, { pick("This Mac only", $0); press("Edit", $0) })
        expect(options == EditOptions(mind: .own) && kept()?.mind == .own, "somebody else is chosen: \(String(describing: options)) \(kept()?.signature ?? "nobody")")

        // The button closes the window by itself. After the sign-in it comes back as it was left, and whoever it was for decides from then on.
        EditOptions(mind: .claude, model: opus.model, effort: .max).remember(.tech)
        var left = await ask(claude: false, codex: true, { type("Keep the test", "Note about this video", $0); pick("High", $0); press("Sign in to Claude…", $0) })
        expect(left == EditOptions(mind: .claude, model: opus.model, note: "Keep the test", errand: .signIn, former: .init(mind: .codex)) && kept() == opus, "away for a sign-in: \(String(describing: left))")
        options = await ask(claude: true, codex: true, after: left, { press("Edit", $0) })
        expect(options == EditOptions(mind: .claude, model: opus.model, note: "Keep the test") && kept() == .init(mind: .claude, model: opus.model), "and back: \(String(describing: options)) \(kept()?.signature ?? "nobody")")
        // So does the entry in the menu. When it was no use, nobody was chosen by it.
        forget()
        left = await ask(claude: false, codex: false, { pick("Sign in to ChatGPT…", $0) })
        expect(left == EditOptions(mind: .codex, errand: .signIn, former: .init(mind: .own)) && kept() == nil, "from the menu: \(String(describing: left))")
        options = await ask(claude: false, codex: false, after: left, { press("Edit", $0) })
        expect(options == EditOptions(mind: .own) && kept() == nil, "it was no use: \(String(describing: options)) \(kept()?.signature ?? "nobody")")
        options = await ask(claude: false, codex: true, after: left, { press("Edit", $0) })
        expect(options == EditOptions(mind: .codex) && kept() == .init(mind: .codex), "it worked: \(String(describing: options)) \(kept()?.signature ?? "nobody")")

        // A slip in a level: the window comes up once more, says so, and nothing else is lost.
        var told = ""
        options = await ask(claude: true, codex: true, { type("loud", "Speech level in dB", $0); type("Keep the test", "Note about this video", $0); pick("Claude Opus 5.6", $0); press("Edit", $0) }, { told = $0.informativeText; type("-6", "Speech level in dB", $0); press("Edit", $0) })
        expect(options == EditOptions(mind: .claude, model: opus.model, levels: .init(speech: -6), note: "Keep the test") && told.hasPrefix("Type each level as a number") && kept() == .init(mind: .claude, model: opus.model), "once more: \(String(describing: options)) \(told)")
        // A model and an effort chosen by hand, a slip in a level, and then the sign-in that has run out: it is for what was chosen by hand.
        EditOptions(mind: .claude, model: opus.model, effort: .max).remember(.tech)
        UserDefaults.standard.set("signIn 2.1.358", forKey: "edit.lack.claude")
        left = await ask(claude: true, codex: true, { pick("Claude Haiku 5.5", $0); pick("Low", $0); type("loud", "Speech level in dB", $0); press("Edit", $0) }, { type("-6", "Speech level in dB", $0); press("Sign in to Claude…", $0) })
        expect(left?.agent == .init(mind: .claude, model: "claude-haiku-5-5", effort: .low) && left?.errand == .signIn && left?.levels.speech == -6, "by hand, a slip, and the sign-in: \(String(describing: left))")
        UserDefaults.standard.removeObject(forKey: "edit.lack.claude")
        // So does an effort that was set while somebody stood in.
        left = await ask(claude: false, codex: true, { pick("Low", $0); type("loud", "Speech level in dB", $0); press("Edit", $0) }, { type("-6", "Speech level in dB", $0); press("Sign in to Claude…", $0) })
        expect(left?.agent == .init(mind: .claude, model: opus.model, effort: .low) && left?.errand == .signIn, "an effort by hand, a slip, and the sign-in: \(String(describing: left))")
        // Nobody has approved the sign-in to the other one. What Claude is for has not changed with that.
        for way in ["the button", "the menu"] {
            left = await ask(claude: false, codex: false, after: EditOptions(mind: .codex, errand: .signIn, former: .init(mind: .own)), { if way == "the button" { press("Sign in to Claude…", $0) } else { pick("Sign in to Claude…", $0) } })
            expect(left?.agent == opus && left?.errand == .signIn && left?.former == .init(mind: .own), "after the other one, with \(way): \(String(describing: left))")
        }
        // The other one takes itself to be signed in, and it is not. Whoever decides goes on, and nothing of that is kept.
        UserDefaults.standard.set("signIn 0.900.0", forKey: "edit.lack.codex")
        options = await ask(claude: true, codex: true, after: EditOptions(mind: .codex, effort: .max, errand: .signIn, former: opus), { press("Edit", $0) })
        expect(options?.agent == opus && kept() == opus, "the sign-in of the other one was no use: \(String(describing: options)) \(kept()?.signature ?? "nobody")")
        UserDefaults.standard.removeObject(forKey: "edit.lack.codex")
        EditOptions(mind: .claude, model: opus.model).remember(.tech)

        // The last picks are opened. What else was set is kept, and not who would have decided.
        let leave = "Leave the cut parts in the timeline, switched off (V for on)"
        options = await ask(claude: true, codex: true, picks: [last], { press(leave, $0); pick("ChatGPT (Codex)", $0); press("Open Last Picks", $0) })
        expect(options?.opens == last.id && options?.leaveCuts == true && kept() == .init(mind: .claude, model: opus.model) && EditOptions.remembered(.tech, minds: [.claude]).leaveCuts, "the last picks: \(String(describing: options)) \(kept()?.signature ?? "nobody")")
        options = await ask(claude: true, codex: true, picks: [last], { press(leave, $0); press("Cancel", $0) })
        expect(options == nil && EditOptions.remembered(.tech, minds: [.claude]).leaveCuts, "cancelled: \(String(describing: options))")
        forget()
    }

    // MARK: The report

    static func report() throws {
        /// Four clips: the third has no word in it, of the last nothing stays.
        func shoot(_ frame: RationalTime, _ lengths: [Double]) -> EditShoot {
            var shoot = EditShoot(frame: frame, width: 1920, height: 1080)
            for (index, seconds) in lengths.enumerated() {
                let asset = EditAsset(identifier: "media-\(index)", name: "IMG_\(index + 1)", start: .init(0, 1), length: .init(Int64(seconds * 1000), 1000))
                shoot.recordings.append(.init(name: asset.name, asset: asset, media: MediaReference(), parts: [.init(start: 0, end: seconds)]))
                shoot.seconds += seconds
            }
            return shoot
        }
        let said = phrases([[("So this is-", 2, 3), ("Okay.", 3.4, 3.8), ("So this is the new lamp.", 5, 8), ("", 9, 9.5), ("It has three levels.", 10, 13), ("I would not buy it again.", 20, 23), ("Wait, it is on fire!", 25, 27)],
                            [("Hello?", 0.5, 1), ("Call me on five five five.", 4, 7), ("That is it.", 9, 11)], [("", 3, 4)], [("Test, test.", 1, 3)]])
        var decision = EditDecision()
        (decision.keep, decision.opening, decision.unsure) = ([3, 5, 7, 9, 10], [7], [9, 10])
        (decision.once, decision.careful) = ([.init(ids: [6], why: "an opinion")], [.init(ids: [9], why: "a phone number")])
        /// The cut, put down by hand so that these checks are about the report alone: each line without any air around it.
        func piece(_ recording: Int, _ first: Double, _ end: Double, _ phrases: [Int], isOn: Bool = true, isOpening: Bool = false) -> EditPiece {
            EditPiece(recording: recording, first: Int((first * 30).rounded()), end: Int((end * 30).rounded()), isOn: isOn, phrases: phrases, isOpening: isOpening)
        }
        let teaser = piece(0, 25, 27, [7], isOpening: true), lamp = [piece(0, 5, 8, [3]), piece(0, 10, 13, [5])], fire = piece(0, 25, 27, [7]), call = [piece(1, 4, 7, [9]), piece(1, 9, 11, [10])]
        let cut = [teaser] + lamp + [fire] + call
        // With what went left in: 0:01.8 before the teaser, 0:03 in the middle, a word, a clip without one, and a test at the end.
        let full = [piece(0, 2, 3.8, [1, 2], isOn: false), teaser] + lamp + [piece(0, 20, 23, [6], isOn: false), fire, piece(1, 0.5, 1, [8], isOn: false)] + call + [piece(2, 0, 20, [], isOn: false), piece(3, 1, 3, [12], isOn: false)]
        func report(_ style: EditStyle = .tech, leaveCuts: Bool = false, mind: String = "Claude", _ change: (inout EditReport) -> Void = { _ in }) -> EditReport {
            var report = EditReport(project: "Lamps", name: "Lamps – \(style.title)", event: "Day 1", style: style, mind: mind, shoot: shoot(.init(1, 30), [30, 12, 20, 5]), phrases: said, decision: decision, pieces: leaveCuts ? full : cut, leaveCuts: leaveCuts)
            change(&report)
            return report
        }

        func shoot(_ seconds: [Double]) -> EditShoot { shoot(.init(1, 30), seconds) }

        // The whole of it, once. The video: a teaser of 2 s, then 3 s, 3 s and 2 s of the first clip and 3 s and 2 s of the second.
        expect(report { $0.notes = ["Voices balanced."]; $0.shoot.left = [("title", 2)] }.text == """
        Lamps – Edit Tech
        =================

        Made from “Lamps”, which was not changed. The new project is in the event “Day 1”.
        The video is 0:15 long, from 1:07 of footage in 4 clips. 5 of 10 lines stayed.
        Decided by Claude.
        Voices balanced.

        NOT TAKEN OVER. Copy these across yourself:
          2 titles

        THE TEASER is a copy of “Wait, it is on fire!” (IMG_1 0:25).

        In the lists below the time in front is the place in the new project, and the time in parentheses the place in the clip.

        LINES THAT WENT THOUGH THEY WERE SAID ONLY ONCE. These are the ones to look over.
        To have one back, choose Editing Assistant, then Tech, with this project open, and open the last picks. There every line and every take is one click away, and it makes a new project of them. By hand it goes too: each has a marker in the timeline. Pull out the end of the clip before the marker, or the beginning of the clip after it. Begin with the last one: then the other places stay right. A clip that went as a whole has to be copied from “Lamps”.
          0:08  “I would not buy it again.”
                an opinion (IMG_1 0:20)

        SHOTS IN WHICH NOBODY SPEAKS. There is nothing to judge them by, so they went. A marker stands where they were. Copy from “Lamps” what the video needs:
          0:15  IMG_3, 0:20 long

        PRIVATE THINGS SAID ALOUD in what stayed. Bleep or cut them if they are not for everybody.
          0:10  “Call me on five five five.” – a phone number (IMG_2 0:04)

        CLOSE CALLS THAT STAYED. If the video feels long, start with these.
          0:10  “Call me on five five five. That is it.”

        EVERYTHING ELSE THAT WENT: earlier tries, broken-off lines and scraps. 4 lines, clip by clip.
          IMG_1
            0:02  “So this is- Okay.” (0:02)
          IMG_2
            0:10  “Hello?” (0:00)
          IMG_4, of which nothing stayed
            0:15  “Test, test.” (0:01)

        """, "the report:\n\(report { $0.notes = ["Voices balanced."]; $0.shoot.left = [("title", 2)] }.text)")

        // Looked over by the editor: everything that is not as it was picked, in the order of the video, and how it had been before.
        var looked = EditReview(shoot(.init(1, 30), [30, 12, 20, 5]), phrases: said, decided: decision, style: .tech)
        expect(report { $0.looked = looked }.text.contains("Decided by Claude, looked over by you: nothing changed.\n") && !report { $0.looked = looked }.text.contains("WHAT YOU CHANGED"), "looked over and left as it was")
        looked.set([looked.place[6]!], isOn: true)
        looked.set([looked.place[9]!, looked.rows.count - 2], isOn: false)
        looked.open(with: [])
        looked.pause(.short)
        let own = looked.pieces()
        let after = report { ($0.looked, $0.decision, $0.pieces) = (looked, looked.decision, own) }.text
        expect(after.contains("looked over by you: 4 changes.\n") && after.contains("\nWHAT YOU CHANGED\n") && after.contains("Back in: “I would not buy it again.” (IMG_1 0:20)\n        It had gone with the reason: an opinion\n")
            && after.contains("Out: “Call me on five five five.") && after.contains("  Shorter pauses.\n  There is no teaser.\n") && !after.contains("THE TEASER is"), "what was changed:\n\(after)")

        expect(report().place(of: said[6]) == "0:08", "a line of the teaser is where it comes in the video: \(report().place(of: said[6]))")

        // The window and the report count the same things, and what only follows from a change is said without being counted.
        func changed(_ decision: EditDecision, in clips: EditShoot? = nil, _ phrases: [EditPhrase]? = nil, _ change: (inout EditReview) -> Void) -> (text: String, changes: String, count: Int) {
            let clips = clips ?? shoot([30, 12, 20, 5]), phrases = phrases ?? said
            var review = EditReview(clips, phrases: phrases, decided: decision, style: .tech)
            change(&review)
            let text = report { ($0.shoot, $0.phrases, $0.looked, $0.decision, $0.pieces) = (clips, phrases, review, review.decision, review.pieces()) }.text
            return (text, text.components(separatedBy: "\nWHAT YOU CHANGED\n").dropFirst().first?.components(separatedBy: "\n\n")[0] ?? "", review.changes)
        }
        func row(_ review: EditReview, _ id: Int) -> Int { review.place[id]! }
        // The line of the teaser goes, and the teaser with it: that is one change.
        var made = changed(decision) { $0.set([row($0, 7)], isOn: false) }
        expect(made.count == 1 && made.text.contains("looked over by you: 1 change.") && made.changes == "  0:06  Out: “Wait, it is on fire!” (IMG_1 0:25)\n  There is no teaser, because its line is not in the video as it was.", "the teaser's line: \(made)")
        // Somebody makes a teaser for a video that had none, and then takes its line out again.
        var bare = decision
        bare.opening = []
        made = changed(bare) { $0.open(with: [5]); $0.set([row($0, 5)], isOn: false) }
        expect(made.count == 1 && made.text.contains("looked over by you: 1 change.") && made.changes.hasPrefix("  0:03  Out: “It has three levels.”") && !made.changes.contains("teaser"), "a teaser that came and went: \(made)")
        made = changed(bare) { $0.open(with: [5]) }
        expect(made.count == 1 && made.changes == "  The teaser is the one you chose.", "a teaser of one's own: \(made)")
        made = changed(decision) { $0.open(with: [5]); $0.set([row($0, 5)], isOn: false) }
        expect(made.count == 2 && made.text.contains("looked over by you: 2 changes.") && made.changes.hasSuffix("\n  There is no teaser, because its line is not in the video as it was."), "another teaser, and its line goes: \(made)")
        made = changed(decision) { $0.open(with: []); $0.pause(.long) }
        expect(made.count == 2 && made.changes == "  Longer pauses.\n  There is no teaser.", "no teaser: \(made)")

        // Two takes in two clips, and a shot between two lines. Of the take that is tried and then goes with its line nothing is said: it
        // was never in the picked video.
        let wide = shoot([40, 100, 60]), takes = phrases([[("Here is the first of the lamps.", 1, 4), ("It is the best lamp I have ever used at home.", 6, 9), ("But the cable is a little short.", 11, 13)],
                                                               [("So the first lamp is on the table.", 2, 4), ("It is the best lamp I have ever used at home.", 10, 13.02), ("That is it for today.", 90, 92)]])
        var two = EditDecision()
        (two.keep, two.opening) = ([1, 2, 4, 6], [])
        two.once = [.init(ids: [3], why: "off the point")]
        let several = EditReview(wide, phrases: takes, decided: two, style: .tech), best = row(several, 2)
        expect(several.rows[best].line.takes == [[2], [5]] && several.rows.contains { $0.kind == .shot && $0.recording == 1 && $0.stretch.start == 13.02 }, "two takes, and a shot after the second: \(several.rows.map(\.line.takes))")
        made = changed(two, in: wide, takes) { $0.choose(1, for: best); $0.set([best], isOn: false) }
        expect(made.count == 1 && made.changes == "  0:03  Out: “It is the best lamp I have ever used at home.” (IMG_1 0:06)", "the take that was picked is the one that went: \(made)")
        // The shot after that take is put back, and the take stands at the first one's place: the shot is where it is in the clip. The take ends
        // in the middle of a frame, so both have that one.
        made = changed(two, in: wide, takes) { review in review.choose(1, for: best); review.set([review.rows.firstIndex { $0.kind == .shot && $0.recording == 1 && $0.stretch.start == 13.02 }!], isOn: true) }
        expect(made.count == 2 && made.changes == "  0:03  Take 2 of 2 in place of take 1: “It is the best lamp I have ever used at home.” (IMG_2 0:10)\n  0:08  Back in: IMG_2 0:13, 1:16 in which nobody speaks", "a shot after a take that was moved: \(made)")
        // Beside a take from another clip there is nothing to pull a line out of by hand.
        made = changed(two, in: wide, takes) { $0.choose(1, for: best) }
        expect(made.text.contains(" A clip that went as a whole, or a line beside a take from another clip, has to be copied from “Lamps”.\n"), "what cannot be pulled out: \(made.text)")
        // What was named is back in. The line about the others does not say that nothing was named.
        two.once = [.init(ids: [3], why: "off the point")]
        two.keep = [1, 4, 6]
        made = changed(two, in: wide, takes) { $0.set([row($0, 3)], isOn: true) }
        expect(made.text.contains("look over.\n  None but what you have decided about yourself.\n\nTHESE SEEM TO HAVE BEEN SAID ONLY ONCE, and went"), "the one that was named is back: \(made.text)")
        // Of a clip from which every line went, a shot is back. It is no clip of which nothing stayed.
        two.keep = [4, 5, 6]
        two.once = []
        made = changed(two, in: shoot([60, 100, 60]), takes) { review in review.set([review.rows.firstIndex { $0.kind == .shot && $0.recording == 0 }!], isOn: true) }
        expect(made.changes == "  0:00  Back in: IMG_1 0:13, 0:47 in which nobody speaks" && made.text.contains("\n  IMG_1\n") && !made.text.contains("of which nothing stayed"), "a shot of a clip whose lines all went: \(made.text)")
        // A sentence in two parts. One of them went first, and then the whole of it.
        let halves = phrases([[("Here is the first of the lamps.", 1, 4), ("This lamp is the best one that I have ever used", 6, 9), ("because the light is on for two whole days.", 9.6, 13), ("That is it for today.", 20, 22)]])
        var half = EditDecision()
        half.keep = [1, 2, 3, 4]
        made = changed(half, in: shoot([30]), halves) { $0.set(phrase: 3, isOn: false); $0.set([row($0, 2)], isOn: false) }
        expect(made.count == 1 && made.changes == "  0:03  Out: “This lamp is the best one that I have ever used because the light is on for two whole days.” (IMG_1 0:06)", "all of a line that went: \(made)")
        // The teaser's line in another take: the teaser has it too, and that is one change.
        (two.keep, two.opening, two.once) = ([1, 2, 4, 6], [2], [])
        made = changed(two, in: wide, takes) { $0.choose(1, for: best) }
        expect(made.count == 1 && made.changes.hasPrefix("  0:06  Take 2 of 2 in place of take 1: ") && made.changes.hasSuffix("\n  The teaser has the take you chose, too.") && made.text.contains("THE TEASER is a copy of “It is the best lamp I have ever used at home.” (IMG_2 0:10)."), "the teaser's line in another take: \(made)")

        // With what went still in the timeline, its places are those of the switched-off clips: the one before the teaser at the
        // beginning, the opinion after 1.8 + 2 + 3 + 3 s, the clip without a word after 20.3 s, and the test 20 s later.
        var text = report(leaveCuts: true).text
        expect(text.contains("The video is 0:15 long, from 1:07 of footage") && text.contains("Its timeline is 0:42 long") && text.contains("switched off. To have something back, select it and press V."), "with the cuts left in: \(text)")
        expect(text.contains("  0:09  “I would not buy it again.”") && text.contains("    0:00  “So this is- Okay.” (0:02)") && text.contains("  0:15  “Call me on five five five.”") && text.contains("    0:40  “Test, test.” (0:01)"), "their places: \(text)")
        expect(text.contains("so they went too:\n  0:20  IMG_3, 0:20 long"), "a clip without a word that was left in: \(text)")
        text = report { $0.shoot = shoot(.init(1, 30), [30, 12, 20, 5, 0.5, 0.4]) }.text
        expect(text.contains("  0:15  IMG_3, 0:20 long\n  and 2 clips of less than a second\n"), "scraps without a word: \(text)")
        // A clip without sound that the editor has taken out is among what was changed, and is no shot that went by itself.
        func silent(_ change: (inout EditReport) -> Void = { _ in }) -> String { report { $0.shoot.recordings[2].isMute = true; $0.shoot.recordings[2].asset.hasAudio = false; change(&$0) }.text }
        expect(silent().contains("  0:15  IMG_3, 0:20 long") && silent().contains("CLIPS WITHOUT SOUND."), "a clip without sound: \(silent())")
        text = silent { $0.decision.dropped = [2] }
        expect(!text.contains("IMG_3") && !text.contains("SHOTS IN WHICH") && !text.contains("CLIPS WITHOUT SOUND"), "one that was taken out by hand: \(text)")
        // What is private and in the teaser is heard twice.
        text = report { $0.decision.careful = [.init(ids: [7], why: "a street")] }.text
        expect(text.contains("  0:08  “Wait, it is on fire!” – a street, also in the teaser (IMG_1 0:25)\n"), "private and in the teaser: \(text)")
        // One that is named for a word with a tone on it says so. A tone in the teaser alone does not help it in its place, nor one in
        // another clip.
        text = report { $0.decision.careful = [.init(ids: [7], why: "a street"), .init(ids: [9], why: "Bleep the name."), .init(ids: [10], why: "A street.")]; $0.pieces[0].isBleeped = true; $0.pieces[2].isBleeped = true; $0.pieces[4].isBleeped = true }.text
        expect(text.contains("  0:08  “Wait, it is on fire!” – a street, also in the teaser (IMG_1 0:25)\n") && text.contains("  0:10  “Call me on five five five.” – Bleep the name, one word of it is bleeped already (IMG_2 0:04)\n")
            && text.contains("  0:13  “That is it.” – A street. (IMG_2 0:09)\n"), "private, with a tone on it: \(text)")
        // Out with friends nothing is a try. And the rules on this Mac do not notice what is private.
        text = report(.vlog).text
        expect(text.contains("EXCHANGES THAT WENT, WITH THE REASON. These") && !text.contains("SAID ONLY ONCE") && !text.contains("earlier tries"), "for a vlog: \(text)")
        text = report(mind: "the rules on this Mac") { $0.decision.careful = []; $0.decision.once = [.init(ids: [6], why: "")] }.text
        expect(text.contains("PRIVATE THINGS SAID ALOUD were not looked for") && text.contains("  0:08  “I would not buy it again.” (IMG_1 0:20)\n"), "decided on this Mac: \(text)")
        text = report { $0.decision.careful = []; $0.decision.once = []; $0.decision.unsure = [] }.text
        expect(text.contains("Claude noticed none in what stayed.") && !text.contains("CLOSE CALLS"), "with nothing private and nothing close: \(text)")
        // A finished line that is said nowhere else and went without a reason is not among the tries.
        expect(text.contains("look over.\n  Claude named none.\n\nTHESE SEEM TO HAVE BEEN SAID ONLY ONCE, and went without a reason given. They have no marker:\n  0:08  “I would not buy it again.” (IMG_1 0:20)\n\n")
            && text.contains("scraps. 4 lines, clip by clip.\n  IMG_1\n    0:02  “So this is- Okay.” (0:02)\n  IMG_2\n"), "a line that nobody gave a reason for: \(text)")
        text = report(leaveCuts: true) { report in
            report.decision.keep = [3, 9, 10]
            for index in report.pieces.indices where [[5], [7]].contains(report.pieces[index].phrases) && !report.pieces[index].isOpening { report.pieces[index].isOn = false }
        }.text
        expect(text.contains("  0:09  “I would not buy it again.”\n        an opinion (IMG_1 0:20)\n\nTHESE SEEM TO HAVE BEEN SAID ONLY ONCE TOO, and went without a reason given:\n  0:06  “It has three levels.” (IMG_1 0:10)\n  0:12  “Wait, it is on fire!” (IMG_1 0:25)\n\nSHOTS"),
               "two of them, with a named one between them: \(text)")
        text = report { $0.decision.keep = [9, 10]; $0.decision.once = []; $0.pieces.removeFirst(4) }.text
        expect(text.contains("They have no marker:\n  0:00  “So this is the new lamp. It has three levels. I would not buy it again. Wait, it is on fire!” (IMG_1 0:05)\n\nSHOTS"), "four in a row are one entry: \(text)")
        text = report { $0.decision.keep.insert(6); $0.decision.once = [] }.text
        expect(text.contains("look over.\n  None.\n\nSHOTS"), "with nothing to look over: \(text)")
        text = report(.vlog) { $0.decision.once = [] }.text
        expect(text.contains("look over.\n  None.\n\nSHOTS") && text.contains("    0:02  “So this is- Okay.” (0:02)\n    0:08  “I would not buy it again.” (0:20)\n"), "nothing out with friends is meant to be in, and two cuts with a line between them are two entries: \(text)")
        // A sound without words has no quotation, and a line that got a tone is found where it is.
        text = report { $0.decision.careful = [.init(ids: [4], why: "a name")]; $0.pieces[1].isBleeped = true; $0.pieces[2].isBleeped = true; $0.pieces[4].isBleeped = true; $0.pieces[5].isOn = false; $0.pieces[5].isBleeped = true }.text
        expect(!text.contains("“”") && text.contains("  0:05  a name (IMG_1 0:09)") && text.contains("BLEEPED. A tone can lie a little beside its word, so listen to each: 0:02, 0:05, 0:10. There is one more in what is switched off."), "without words, and with tones: \(text)")

        // Final Cut's clock counts 30 frames to a second where there are 29.97. After an hour and a half that is five seconds.
        let long = phrases([[("The first line.", 1, 3), ("The last line.", 5405.4, 5408), ("One that went.", 5409, 5410)]])
        var far = report { $0.shoot = shoot(.init(1001, 30000), [6000]); $0.phrases = long; $0.decision = EditDecision(); $0.decision.keep = [1, 2]; $0.decision.unsure = [2] }
        far.pieces = [EditPiece(recording: 0, first: 0, end: 162_300, phrases: [1, 2])]
        expect(far.text.contains("  1:30:00  “The last line.”") && far.text.contains("1:30:10  “One that went.” (1:30:09)"), "as the playhead shows it: \(far.text)")
        // That is so as long as the new project counts without dropping frames.
        let project = EditProject(name: "Lamps", event: "Day 1", library: desk, shoot: far.shoot, pieces: far.pieces, files: [desk])
        expect(project.document().contains("tcStart=\"0s\" tcFormat=\"NDF\""), "the clock of the new project")

        // An exchange that goes on for minutes: every word of what went is there, with a new entry every few lines.
        let talk = phrases([(0..<200).map { ("Line number \($0) of a long talk.", Double($0) * 3, Double($0) * 3 + 2) }])
        far = report(.vlog) { $0.shoot = shoot(.init(1, 25), [600]); $0.phrases = talk; $0.decision = EditDecision(); $0.decision.keep = [1]; $0.decision.once = [.init(ids: Array(150...200), why: "about people who are not there")] }
        far.pieces = [EditPiece(recording: 0, first: 0, end: 50, phrases: [1])]
        text = far.text
        expect((1..<149).allSatisfy { text.contains("Line number \($0) of a long talk.") } && (30..<40).contains(text.components(separatedBy: "\n").count), "nothing is left out, in \(text.components(separatedBy: "\n").count) lines")
        expect(text.contains("148 lines, clip by clip.") && text.contains("Line number 156…”\n        about people who are not there (IMG_1 7:27, 1:42 long)"), "a long one that is named is cut short after a word, with its length: \(text)")

        // Their files. A name can hold what a file name cannot.
        let folder = desk.appendingPathComponent("reports"), date = Date(timeIntervalSince1970: 1_800_000_000)
        func file(_ name: String) -> String { (try? EditReport.file(name, date: date, in: folder).lastPathComponent) ?? "" }
        expect(file("Day 1/2: Lamps").hasPrefix("Day 1-2- Lamps 20") && file(".hidden").hasPrefix("-hidden 20") && file(String(repeating: "漢", count: 300)).utf8.count < 230 && files.fileExists(atPath: folder.path), "file names")
        expect(EditReport.clock(59.9) == "0:59" && EditReport.clock(3600) == "1:00:00" && EditReport.clock(-1) == "0:00", "times")
    }
}

extension EditDialog.Subject {
    func with(_ change: (inout Self) -> Void) -> Self { var other = self; change(&other); return other }
}
