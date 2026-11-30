import AppKit

enum CaptionAction {
    case selection
    case existing
    case resume(CaptionReceipt)
}

@MainActor
final class CaptionWorkflow {
    private let recovery = CaptionRecovery()
    private let status: (String) -> Void
    init(status: @escaping (String) -> Void) { self.status = status }

    var hasPending: Bool { recovery.receipts.values.contains { !$0.finished } }

    func forgetPending(_ id: String?) {
        if let id, recovery.receipts[id]?.finished == false { recovery.discard(id) }
    }

    /// The editor can also start speech from Final Cut's own menu. Observe the
    /// selected source while its speech sheet is open, without pressing Generate.
    func observeNativeSpeech(in fcp: FinalCut) {
        let selection = fcp.selected
        guard selection.count == 1 else { return }
        let source = TimelineClip(selection[0])
        guard source.element.role == "AXLayoutItem", !source.isTitle,
              !source.start.isEmpty, !source.end.isEmpty else { return }
        let project = captionFingerprint(fcp.projectName)
        let id = source.sourceID(in:project)
        guard recovery.receipts[id]?.finished != false else { return }
        let before = fcp.titles().filter { $0.isOutline && source.contains($0) }
        recovery.save(CaptionReceipt(project:project, source:id, before:Set(before.map(\.captionID))))
    }

    /// Recover only when the editor returns to the project and the originating
    /// source or one of its known titles is selected. Never start speech from a timer.
    func resumable(in fcp: FinalCut, selection: [AXUIElement]) -> CaptionReceipt? {
        guard selection.count == 1, fcp.activeSheet == nil else { return nil }
        let project = captionFingerprint(fcp.projectName)
        let clip = TimelineClip(selection[0])
        if clip.isOutline {
            return recovery.receipts.values.first {
                !$0.finished && $0.project == project && $0.titles.contains(clip.captionID)
            }
        }
        guard let receipt = recovery.receipts[clip.sourceID(in:project)], !receipt.finished else { return nil }
        let current = fcp.titles().filter { $0.isOutline && clip.contains($0) }
        return receipt.candidates(from:Set(current.map(\.captionID))).isEmpty ? nil : receipt
    }

    func run(_ action: CaptionAction, in fcp: FinalCut, selection: [AXUIElement]) async throws -> String {
        try fcp.checkProject()
        let project = captionFingerprint(fcp.projectName)
        var targets: [TimelineClip]
        var receipt: CaptionReceipt?

        switch action {
        case .existing:
            targets = fcp.titles().filter(\.isOutline)
            guard !targets.isEmpty else { throw CaptionError("This timeline has no generated SF Outline titles to quote.") }
        case .resume(let pending):
            let all = fcp.titles().filter(\.isOutline)
            let selected = selection.map(TimelineClip.init)
            guard pending.project == project, selected.count == 1, let clip = selected.first else {
                throw CaptionError("Select the original clip to finish its pending quotation marks.")
            }
            let current: [TimelineClip]
            if clip.sourceID(in: project) == pending.source {
                current = all.filter { clip.contains($0) }
            } else if clip.isOutline && pending.titles.contains(clip.captionID) {
                current = all.filter { pending.titles.contains($0.captionID) }
            } else {
                throw CaptionError("The timeline selection changed.")
            }
            let ids = pending.candidates(from:Set(current.map(\.captionID)))
            targets = current.filter { ids.contains($0.captionID) }
            guard !targets.isEmpty else { throw CaptionError("The pending titles have moved or been removed.") }
            receipt = pending
        case .selection:
            let clips = selection.map(TimelineClip.init)
            guard !clips.isEmpty else { throw CaptionError("Click the body of a speaking clip in your timeline, then press ⇧⌘J.") }
            if clips.allSatisfy(\.isOutline) {
                targets = clips
            } else {
                guard clips.count == 1, let source = clips.first, !source.isTitle,
                      source.element.role == "AXLayoutItem", !source.start.isEmpty, !source.end.isEmpty else {
                    throw CaptionError("Select one speaking clip, or select generated SF Outline titles.")
                }
                let before = fcp.titles()
                let outline = before.filter { $0.isOutline && source.contains($0) }
                let sourceID = source.sourceID(in:project)
                let currentIDs = Set(outline.map(\.captionID))
                let prior = recovery.receipts[sourceID]
                let reusable = prior?.candidates(from:currentIDs) ?? []
                if !reusable.isEmpty {
                    targets = outline.filter { reusable.contains($0.captionID) }
                    receipt = prior
                } else {
                    let pending = CaptionReceipt(project:project, source:sourceID, before:currentIDs)
                    if prior?.finished == false && fcp.activeSheet != nil {
                        receipt = prior
                    } else {
                        try fcp.select(source.element)
                        recovery.save(pending)
                        do { try fcp.generate() } catch {
                            if let prior { recovery.save(prior) } else { recovery.discard(sourceID) }
                            throw error
                        }
                        receipt = pending
                    }
                    status("Transcribing the selected clip…")
                    targets = try await generatedTitles(fcp, source:source, sourceID:sourceID, existing:Set(before.map(\.key)))
                }
            }
        }

        if var saved = receipt {
            saved.titles = Set(targets.map(\.captionID))
            saved.finished = false
            recovery.save(saved)
            receipt = saved
        }
        try await fcp.waitForProject()
        try fcp.showInspector()
        var changed = 0
        for (index, entry) in targets.enumerated() {
            try await fcp.waitForProject()
            var target = entry
            if target.element.role != "AXLayoutItem" {
                let matches = fcp.titles().filter { $0.key == entry.key }
                guard matches.count == 1 else { throw CaptionError("The title list changed. Select the source clip to finish quoting.") }
                target = matches[0]
            }
            status("Quoting title \(index + 1) of \(targets.count)…")
            if try await fcp.quote(target) { changed += 1 }
        }

        if var saved = receipt {
            saved.finished = true
            recovery.save(saved)
        }
        try await fcp.waitForProject()
        if !selection.isEmpty && selection.allSatisfy({ $0.role == "AXLayoutItem" }) {
            _ = fcp.area.set("AXSelectedChildren", selection as CFArray)
            _ = fcp.area.set("AXFocused", kCFBooleanTrue)
        }
        if changed == 0 { return targets.count == 1 ? "The title is already quoted." : "All \(targets.count) titles are already quoted." }
        return "Quoted \(changed) \(changed == 1 ? "title" : "titles")."
    }

    private func generatedTitles(_ fcp: FinalCut, source: TimelineClip, sourceID: String, existing: Set<TimelineClip.Key>) async throws -> [TimelineClip] {
        let deadline = Date().addingTimeInterval(600)
        var previous = Set<TimelineClip.Key>()
        var stableSince = Date()
        var confirmedLanguage = false
        var lastProgress: Date?
        var sawProgress = false
        while Date() < deadline {
            try await pause(350)
            try await fcp.waitForProject()
            if !confirmedLanguage { confirmedLanguage = fcp.confirmLanguageIfShown() }
            if let sheet = fcp.activeSheet {
                if sheet.firstDescendant(depth:3, matching:{ $0.role == "AXProgressIndicator" }) != nil {
                    sawProgress = true
                    lastProgress = Date()
                }
                continue
            }
            let added = fcp.titles().filter { source.contains($0) && !existing.contains($0.key) }
            let keys = Set(added.map(\.key))
            if keys.isEmpty, sawProgress, let lastProgress, Date().timeIntervalSince(lastProgress) > 8 {
                forgetPending(sourceID)
                throw CaptionError("Final Cut finished without adding new titles. Check the clip’s speech and the default subtitle.")
            }
            if keys != previous {
                previous = keys
                stableSince = Date()
            } else if !keys.isEmpty && Date().timeIntervalSince(stableSince) >= 1.4 {
                let outline = added.filter(\.isOutline)
                guard !outline.isEmpty else {
                    forgetPending(sourceID)
                    throw CaptionError("Set SF Outline as Final Cut’s default subtitle, then generate captions on a fresh clip.")
                }
                return outline
            }
        }
        forgetPending(sourceID)
        throw CaptionError("No new titles appeared. Check Final Cut’s speech result. You can quote generated titles from the quotation-mark menu.")
    }
}
