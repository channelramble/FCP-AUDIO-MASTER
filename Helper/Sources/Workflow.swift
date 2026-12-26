import AppKit

/// Captions the selected timeline clip: copy it, transcribe its audio, paste quoted titles above it.
@MainActor
struct CaptionWorkflow {
    var status: (String) -> Void = { _ in }
    /// When set, the helper stops before changing the timeline and saves what it would paste here.
    var rehearsal: URL?
    /// Caption a clip even when it already has captions. Used when testing.
    var again = false
    var language = UserDefaults.standard.string(forKey: "language") ?? "en-US"
    /// When set, the helper refuses to caption in any project but this one. Used when testing.
    var onlyProject: String?
    /// How long this caption may take, and who is told when that changes.
    var limit = CaptionLimit()
    var limited: (CaptionLimit) -> Void = { _ in }

    func run() async throws -> String {
        // Opting in while a command is already running must not send its transcript.
        let reviewer: CaptionReviewer = rehearsal == nil ? .saved : .off
        let fcp = try FinalCut()
        if let onlyProject, fcp.projectName != onlyProject {
            throw CaptionError("Final Cut is showing “\(fcp.projectName)”, not “\(onlyProject)”. Nothing was changed.")
        }
        let selection = fcp.selected
        guard selection.count == 1, let element = selection.first else {
            throw CaptionError(selection.isEmpty ? "Click a speaking clip in the timeline, then press ⇧⌘J."
                                                 : "Select one speaking clip, then press ⇧⌘J.")
        }
        let item = TimelineItem(element)
        guard !item.isTitle, element.role == "AXLayoutItem" else {
            throw CaptionError("That is a title. Click the speaking clip under it, then press ⇧⌘J.")
        }
        // Final Cut gives no timecode for a clip that is only a few points wide. Until 3.4.2 such a clip was called a title.
        guard !item.start.isEmpty, !item.end.isEmpty else {
            throw CaptionError("“\(item.name)” is too narrow to work with at this zoom. Zoom in on it (⌘+), then press ⇧⌘J again.")
        }
        let existing = fcp.captions(), view = fcp.bar?.attribute("AXValue")
        status("Captioning “\(item.name)”…")

        // Borrow the clipboard to ask Final Cut what the selected clip is made of. The `defer` is for the ways out before the
        // clip has been read. After that the loan is over and it does nothing.
        let loan = try ClipboardLoan.shared.borrow()
        defer { ClipboardLoan.shared.end(loan) }
        guard let copied = try await copy(in: fcp) else {
            throw CaptionError("Final Cut did not copy the clip. Click it in the timeline and try again.")
        }
        if let rehearsal {
            try FileManager.default.createDirectory(at: rehearsal, withIntermediateDirectories: true)
            try copied.write(to: rehearsal.appendingPathComponent("clip.archive"))
        }
        var clip = try SourceClip(clipboard: copied)
        CaptionLog.note("clip copied: \(item.name)")
        if clip.isBare {
            if let timeline = try await timeline(beside: element, in: fcp) { clip.play(in: timeline) }
            else { CaptionLog.note("the timeline's frame rate is not known, the clip's own is used") }
        }
        // Given back before the listening, which can take a minute, and borrowed again for the paste. Until 3.4.2 it was held
        // all along: what the editor copied meanwhile was lost, and so was what they had when a second press overtook this.
        ClipboardLoan.shared.end(loan)
        // A long clip takes longer to hear, and gets that time.
        var limit = self.limit
        limit.clip = clip.duration
        limited(limit)

        let media = try clip.media(editor: fcp.process.processIdentifier)
        // The first caption in a language may have to wait for Apple's speech model. That is said, and has no limit.
        do {
            try await Transcriber.locale(for: language) { waiting in
                if waiting { limit.pause() } else { limit.resume() }
                limited(limit)
                CaptionLog.note(waiting ? "waiting for Apple's speech model" : "no longer waiting for it")
                status(waiting ? SpeechModel.notice : "Captioning “\(item.name)”…")
            }
        } catch {
            if !SpeechModel.fault.isEmpty { CaptionLog.note("speech model: \(SpeechModel.fault)") }
            throw error
        }
        var alternate = [SpokenWord]()
        var words = try await Transcriber.clipWords(in: media, from: clip.mediaStart, to: clip.mediaEnd, language: language)
        // Whisper hears the clip too, when it is on this Mac, and the better of the two hearings is used (`SecondOpinion`).
        var mode = ""
        let useWhisper = SecondOpinion.needed(words)
        if SecondOpinion.available, SecondOpinion.hears(language), useWhisper || reviewer != .off {
            CaptionLog.note("asking Whisper (\(words.count) words heard)")
            if let second = await SecondOpinion.words(beside: words, media: media, from: clip.mediaStart, to: clip.mediaEnd, language: language, until: limit.whisperEnds, alternate: reviewer != .off) {
                if useWhisper {
                    alternate = words
                    words = second
                    mode = " (Whisper)"
                } else {
                    alternate = second
                }
            } else { CaptionLog.note("nothing from Whisper, Apple's words stand") }
        }
        // A caption that was given up on while it listened must not go on to paste over a newer one.
        try Task.checkCancellation()
        func captions() -> [CaptionTitle] {
            CaptionBuilder.titles(words: clip.played(words), clipStart: clip.mediaStart, clipFrames: clip.frames, frame: clip.format.frameDuration.seconds)
        }
        var titles = captions()
        CaptionLog.note("heard \(words.count) words, \(titles.count) captions")
        if let rehearsal {
            let heard = words.map { String(format: "%.2f–%.2f %.2f %@", $0.start, $0.end, $0.confidence, $0.text) }.joined(separator: "\n")
            try heard.write(to: rehearsal.appendingPathComponent("words.txt"), atomically: true, encoding: .utf8)
        }
        guard !titles.isEmpty else { throw CaptionError("No speech found in “\(item.name)”.") }
        // Captions over the same stretch of time may be another clip's: one connected above or below this one. Final Cut
        // does not say which clip a caption was made for, so the words decide, and where they stand. This clip has its
        // captions when a quarter or more of the captions it would get are already there, within half a second of
        // their place. A caption reworded by hand no longer counts.
        let rate = Int((1 / clip.format.frameDuration.seconds).rounded())
        let origin = MixDriver.frame(of: item.start, rate: rate)
        func checkExisting(_ titles: [CaptionTitle], against existing: [TimelineItem]) throws {
            let byName = Dictionary(grouping: existing) { Self.oneLine($0.name) }
            let same = titles.filter { title in
                (byName[Self.oneLine("\(title.text) - SF Outline")] ?? []).contains { caption in
                    guard item.contains(caption) else { return false }
                    guard let origin, let place = MixDriver.frame(of: caption.start, rate: rate) else { return true }
                    return abs(place - origin - title.startFrame) <= rate / 2
                }
            }.count
            guard again || same == 0 || same * 4 < titles.count else {
                throw CaptionError("“\(item.name)” already has captions. Delete them first to caption it again.")
            }
        }
        try checkExisting(titles, against: existing)
        let beforeReview = titles
        // The editor may have changed providers or opted out while the recognizers were listening.
        if reviewer != .off, reviewer == .saved {
            let frame = clip.format.frameDuration.seconds
            let alternative = CaptionBuilder.titles(words: clip.played(alternate), clipStart: clip.mediaStart, clipFrames: clip.frames, frame: frame)
            let seconds = min(600.0, 180.0 + clip.duration * 0.3)
            // Include time for the installed tool to identify its version before the review itself.
            limit.reviewWait = seconds + 75
            limited(limit)
            status("Checking captions with \(reviewer.title)…")
            let began = Date()
            do {
                let fixes = try await reviewer.review(titles, alternate: alternative == titles ? [] : alternative, frame: frame, within: seconds)
                titles = CaptionReviewer.applying(fixes, to: titles)
                mode += " (\(reviewer.title))"
            } catch {
                try Task.checkCancellation()
                let reason = (error as? CaptionReviewProblem)?.localReason ?? "AI review unavailable"
                CaptionLog.note("\(reason). Keeping local captions.")
                mode += " (\(reason), local captions used)"
            }
            try Task.checkCancellation()
            limit.reviewWait = max(0, Date().timeIntervalSince(began))
            limited(limit)
            if titles != beforeReview { try checkExisting(titles, against: existing) }
        }

        guard let template = Bundle.main.url(forResource: "ConnectedTitle", withExtension: "plist").flatMap({ try? Data(contentsOf: $0) }) else {
            throw CaptionError("FCP Toolkit is incomplete. Reinstall it.")
        }
        // The font and size chosen with Customize Captions. A font that has gone from this Mac would leave Final Cut to
        // pick one of its own, so the title's own font is used then, and the message says so.
        var style = CaptionStyle.saved
        var styleNote = ""
        if let font = style.font, !CaptionFonts.installed(font) {
            styleNote = ". “\(font)” is not on this Mac, so the standard font was used"
            style.font = nil
        }
        func archive(_ titles: [CaptionTitle]) throws -> Data {
            try TitleArchive.clipboard(template: template, titles: titles, clipFrames: clip.frames, format: clip.format, templateFile: Self.templateFile(for: fcp.process), style: style)
        }
        if let rehearsal {
            try archive(titles).write(to: rehearsal.appendingPathComponent("titles.archive"))
            return "Rehearsed \(titles.count): " + titles.map { "\($0.text) [\($0.startFrame)+\($0.frames)]" }.joined(separator: " ")
        }

        // Listening takes a moment, and the editor may have moved on. The clip has to be where it was. Its end may have been
        // trimmed: then there are no captions for what is not there any more.
        let current = try FinalCut()
        guard current.projectName == fcp.projectName else { throw Self.changed }
        var found = Self.find(item, in: current, trimmed: true)
        // Final Cut gives no timecode for a clip that was scrolled out of view. The paste brings it back there in any case. Until
        // 3.4.2 a caption was lost when the timeline was scrolled on meanwhile.
        if found == nil, let view, let bar = current.bar, bar.set("AXValue", view) {
            try await Task.sleep(nanoseconds: 650_000_000)
            found = Self.find(item, in: current, trimmed: true)
        }
        guard let now = found else { throw Self.changed }
        var local = beforeReview
        if now.end != item.end, let origin, let end = MixDriver.frame(of: now.end, rate: rate) {
            clip.frames = min(clip.frames, end - origin)
            local = captions()
            // Keep corrections only for titles still identical after the trim. Never paste removed words.
            titles = local.enumerated().map { index, local in
                beforeReview.indices.contains(index) && beforeReview[index] == local ? titles[index] : local
            }
        }
        guard !titles.isEmpty else { throw Self.changed }
        try await paste(archive(titles), onto: now, titles: titles, clip: clip, in: current) { latest in
            // A title may have been added or brought into view in the minutes a review takes.
            // Test both readings against the same fresh list used to identify the pasted titles.
            try checkExisting(titles, against: latest)
            if local != titles { try checkExisting(local, against: latest) }
        }
        CaptionLog.note("pasted and checked")
        let summary = titles.count == 1 ? titles[0].text : "\(titles.count) captions"
        return "Added \(summary)\(mode)\(styleNote)"
    }

    private static let changed = CaptionError("The timeline changed while transcribing. Select the clip and press ⇧⌘J again.")

    /// An item as it is drawn now: the same label at the same place. When titles come in, Final Cut counts everything that hangs on a
    /// clip anew: what was a connected sound is another item then, mostly one of the new captions. Until 3.4.2 its place was looked up
    /// there, and the captions of nearly every voice-over were taken back as misplaced. With `trimmed`, its end may be another one.
    private static func find(_ item: TimelineItem, in fcp: FinalCut, trimmed: Bool = false) -> TimelineItem? {
        func isThere(_ now: TimelineItem) -> Bool { now.label == item.label && now.start == item.start && !now.end.isEmpty }
        let own = TimelineItem(item.element)
        if isThere(own), own.end == item.end { return own }
        let all = [own] + fcp.items { $0 == item.label }.map(TimelineItem.init)
        return all.first { isThere($0) && $0.end == item.end } ?? (trimmed ? all.first(where: isThere) : nil)
    }

    /// Has Final Cut copy what is selected, and gives back what it put on the clipboard. Whoever asks has borrowed the clipboard.
    private func copy(in fcp: FinalCut) async throws -> Data? {
        let pasteboard = NSPasteboard.general, type = NSPasteboard.PasteboardType(finalCutClipboardType)
        _ = fcp.area.set("AXFocused", kCFBooleanTrue)
        let change = pasteboard.changeCount
        try await fcp.choose(["Edit", "Copy"])
        try await waitForClipboard(pasteboard, after: change)
        // The clipboard changes a moment before Final Cut has put the clip on it.
        var arrived = pasteboard.data(forType: type)
        for _ in 0..<20 where arrived == nil {
            try await Task.sleep(nanoseconds: 75_000_000)
            arrived = pasteboard.data(forType: type)
        }
        return arrived
    }

    /// The format of the open timeline. A sound that hangs on a clip is copied without it. A title, a clip with a picture, a gap or a sound
    /// of the main storyline brings it along, so one of those is copied for it, a title first, since that is the smallest. Then the sound
    /// is selected again. Without an answer the caption goes on: most sounds come from a film of the project's own rate.
    private func timeline(beside own: AXUIElement, in fcp: FinalCut) async throws -> TimelineFormat? {
        let sound = TimelineItem(own), began = ProcessInfo.processInfo.systemUptime
        let isTitle = { (label: String) in label.hasPrefix("Title: ") }, isSound = { (label: String) in label.hasPrefix("Audio-Clip: ") }
        defer { _ = fcp.select([own]) }
        for wanted in [isTitle, { !isTitle($0) && !isSound($0) }, isSound] {
            var tries = 0
            for other in fcp.items(wanted).prefix(20) where tries < 3 && ProcessInfo.processInfo.systemUptime - began < 12 {
                // What is only a few points wide has no timecode. What lies past the edge of the view may have one, and is then
                // not selected, though Final Cut says it was.
                let item = TimelineItem(other)
                guard !item.start.isEmpty, item.label != sound.label || item.start != sound.start, fcp.select([other]), try await isSelected(item, in: fcp) else { continue }
                tries += 1
                do {
                    if let copied = try await copy(in: fcp), let format = SourceClip.timeline(of: copied) { return format }
                } catch { try Task.checkCancellation() }
            }
        }
        return nil
    }

    private func isSelected(_ item: TimelineItem, in fcp: FinalCut) async throws -> Bool {
        for _ in 0..<5 {
            let now = fcp.selected
            if now.count == 1, let one = now.first.map(TimelineItem.init), one.label == item.label, one.start == item.start { return true }
            try await Task.sleep(nanoseconds: 70_000_000)
        }
        return false
    }

    /// A manual wrap may show up as a line break in a title's accessibility label. Compare
    /// spoken words without the wrap, but keep the exact label when identifying a selection.
    private static func oneLine(_ name: String) -> String { name.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    private func paste(_ data: Data, onto item: TimelineItem, titles: [CaptionTitle], clip: SourceClip, in fcp: FinalCut, beforePaste: ([TimelineItem]) throws -> Void) async throws {
        let pasteboard = NSPasteboard.general
        // With skimming on, Final Cut pastes under the pointer. Pause it so the playhead decides.
        // The command is a toggle, so choosing it a second time always restores the editor's setting.
        let skimming = fcp.isChecked(["View", "Skimming"])
        if skimming { try await fcp.choose(["View", "Skimming"]) }
        defer { if skimming { _ = fcp.menuItem(["View", "Skimming"])?.press() } }

        func current() -> AXUIElement? { Self.find(item, in: fcp)?.element }
        func sameTimeline() -> Bool {
            guard let now = try? FinalCut() else { return false }
            return now.process.processIdentifier == fcp.process.processIdentifier && now.projectName == fcp.projectName
        }
        func goToClipStart() async throws -> Bool {
            guard let clip = current(), fcp.select([clip]) else { return false }
            try await fcp.choose(["Mark", "Go to", "Range Start"])
            for _ in 0..<20 {
                if fcp.playhead == item.start { return true }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            return false
        }
        guard try await goToClipStart() else { throw CaptionError("Could not move the playhead to the start of “\(item.name)”.") }

        // Final Cut only lists the captions it is drawing, and moving the playhead may have scrolled others into view.
        // So the captions already there are listed now, at the last moment, or an older one would be taken for a new one.
        let existing = fcp.captions()
        try beforePaste(existing)
        guard sameTimeline(), current() != nil, fcp.playhead == item.start else { throw Self.changed }
        let loan = try ClipboardLoan.shared.borrow()
        defer { ClipboardLoan.shared.end(loan) }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType(finalCutClipboardType))
        try await fcp.choose(["Edit", "Paste"])

        // Find the titles Final Cut added: ones that were not there a moment ago and carry the words just pasted.
        // Only those may ever be removed again.
        func key(_ title: TimelineItem) -> String { "\(title.label)|\(title.start)|\(title.end)" }
        var known = [String: Int]()
        for title in existing { known[key(title), default: 0] += 1 }
        let pasted = Set(titles.map { Self.oneLine("\($0.text) - SF Outline") })
        func newTitles() -> [TimelineItem] {
            var remaining = known
            return fcp.captions().filter { title in
                if let count = remaining[key(title)], count > 0 { remaining[key(title)] = count - 1; return false }
                return pasted.contains(Self.oneLine(title.name))
            }
        }
        var added = [TimelineItem]()
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 150_000_000)
            added = newTitles()
            if added.count >= titles.count { break }
        }
        // Final Cut lays the timeline out again after a paste, and for a moment the clip and the new titles have no
        // timecode or an old one. Judged in that moment, good captions were taken for misplaced and removed.
        // So wait until the clip reads as it did, then look at the titles once more.
        var stands = current() != nil
        for _ in 0..<10 where !stands {
            try await Task.sleep(nanoseconds: 150_000_000)
            stands = current() != nil
        }
        // An older caption with the same words has none for a moment either, and looks like one of the new ones then. There cannot be
        // more of those than were pasted.
        for _ in 0..<8 {
            try await Task.sleep(nanoseconds: 200_000_000)
            let settled = newTitles()
            if settled.count >= added.count || added.count > titles.count { added = settled }
            if added.count <= titles.count { break }
        }
        let rate = Int((1 / clip.format.frameDuration.seconds).rounded())
        // Final Cut only gives timecodes for titles it is drawing. On a clip wider than the view, the titles out of
        // sight cannot be checked, and that is not a reason to take the captions back. Only a title seen in the wrong place is.
        let readable = added.filter { !$0.start.isEmpty && !$0.end.isEmpty }
        let sorted = readable.sorted { TimelineItem.fields($0.start).lexicographicallyPrecedes(TimelineItem.fields($1.start)) }
        var placed = !added.isEmpty && added.count <= titles.count && stands && sorted.allSatisfy { item.contains($0) }
        if placed, added.count == titles.count, readable.count == added.count, let first = sorted.first,
           let offset = TimelineItem.frames(from: item.start, to: first.start, rate: rate) {
            placed = offset == titles[0].startFrame
        }
        func selection() -> [String] { fcp.selected.map { key(TimelineItem($0)) }.sorted() }
        let expected = added.map(key).sorted()
        let selected = selection()
        let mayReselect = selected.isEmpty || selected == [key(item)] || selected == expected
        guard placed else {
            CaptionLog.note("misplaced: \(added.count) of \(titles.count) there, \(readable.count) with a place, from \(sorted.first?.start ?? "-") to \(sorted.last?.end ?? "-"), wanted from frame \(titles[0].startFrame) of \(item.start) to \(item.end)\(stands ? "" : ", where the clip is no longer")")
            // A misplaced paste is a single shift of the complete batch. A partial match could
            // be an older title that just came into view or one the editor has already changed.
            guard !added.isEmpty else { throw CaptionError("Final Cut did not paste the captions for “\(item.name)”. Try again.") }
            func exactBatch() -> Bool {
                guard sorted.count == titles.count, added.count == sorted.count, let first = sorted.first,
                      let beginning = TimelineItem.frames(from: item.start, to: first.start, rate: rate) else { return false }
                let shift = beginning - titles[0].startFrame
                return shift != 0 && zip(sorted, titles).allSatisfy { actual, wanted in
                    known[key(actual)] == nil && actual.name == "\(wanted.text) - SF Outline" &&
                        TimelineItem.frames(from: item.start, to: actual.start, rate: rate) == shift + wanted.startFrame &&
                        TimelineItem.frames(from: actual.start, to: actual.end, rate: rate) == wanted.frames
                }
            }
            var removed = false
            if mayReselect, exactBatch(), !fcp.projectName.isEmpty, sameTimeline(), current() != nil,
               fcp.undoTitle == "Undo Paste", fcp.select(added.map(\.element)) {
                try await Task.sleep(nanoseconds: 200_000_000)
                // AX items are addressed by position. Check the old titles as well as the ones
                // selected, then press once. A retry while the menu is dimmed can hit another selection.
                if sameTimeline(), current() != nil, fcp.blockingWindow == nil,
                   fcp.captions().map(key).sorted() == (existing + added).map(key).sorted(),
                   let delete = fcp.menuItem(["Edit", "Delete"]), (delete.attribute("AXEnabled") as? NSNumber)?.boolValue == true,
                   fcp.undoTitle == "Undo Paste", (fcp.area.attribute("AXFocused") as? NSNumber)?.boolValue == true,
                   selection() == expected, !Task.isCancelled {
                    removed = delete.press()
                }
            }
            if removed, let clip = current() { _ = fcp.select([clip]) }
            throw CaptionError(removed ? "Final Cut misplaced the captions for “\(item.name)”, so they were removed. Try again."
                                       : "Could not verify the captions for “\(item.name)”. Check their placement in the timeline. Nothing was removed.")
        }
        // Leave the clip selected unless the editor has moved on since the paste.
        if mayReselect, sameTimeline() { _ = try? await goToClipStart() }
    }

    /// Waits for a copy as long as the balance does. One that came later would take the place of what the editor had copied.
    private func waitForClipboard(_ pasteboard: NSPasteboard, after change: Int) async throws {
        for _ in 0..<107 {
            if pasteboard.changeCount != change { return }
            try await Task.sleep(nanoseconds: 75_000_000)
        }
        throw CaptionError("Final Cut did not copy the clip. Click it in the timeline and try again.")
    }

    /// Where the running editor reads the SF Outline title from. The sandboxed edition sees its own Movies folder.
    static func templateFile(for process: NSRunningApplication) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = "Movies/Motion Templates.localized/Titles.localized/Outline Captions/SF Outline/SF Outline.moti"
        let container = home.appendingPathComponent("Library/Containers/\(process.bundleIdentifier ?? "")/Data")
        let sandboxed = FileManager.default.fileExists(atPath: container.appendingPathComponent("Movies").path)
        return (sandboxed ? container : home).appendingPathComponent(path)
    }
}
