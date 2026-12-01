import AppKit

enum CaptionAction {
    case selection
    case existing
}

@MainActor
final class CaptionWorkflow {
    private let recovery = CaptionRecovery()
    private let status: (String) -> Void
    init(status: @escaping (String) -> Void) { self.status = status }

    func forgetPending(_ id: String?) {
        if let id, recovery.receipts[id]?.finished == false { recovery.discard(id) }
    }

    func run(_ action: CaptionAction, in fcp: FinalCut, selection: [AXUIElement]) async throws -> String {
        var fcp = fcp
        try fcp.checkProject()
        let project = captionFingerprint(fcp.projectName)
        var targets: [TimelineClip]
        var receipt: CaptionReceipt?

        switch action {
        case .existing:
            targets = fcp.titles().filter(\.isOutline)
            guard !targets.isEmpty else { throw CaptionError("This timeline has no generated SF Outline titles to quote.") }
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
                        do { try await fcp.generate(for: source.element) } catch {
                            if let prior { recovery.save(prior) } else { recovery.discard(sourceID) }
                            throw error
                        }
                        receipt = pending
                    }
                    status("Transcribing the selected clip…")
                    targets = try await generatedTitles(fcp, source:source, sourceID:sourceID, existing:Set(before.map(\.key)))
                    fcp = try fcp.currentTimeline()
                }
            }
        }

        if var saved = receipt {
            saved.titles = Set(targets.map(\.captionID))
            saved.finished = false
            recovery.save(saved)
            receipt = saved
        }
        try fcp.checkProject()
        try fcp.showInspector()
        var changed = 0
        for (index, entry) in targets.enumerated() {
            try fcp.checkProject()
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
        try fcp.checkProject()
        if !selection.isEmpty && selection.allSatisfy({ $0.role == "AXLayoutItem" }) {
            _ = fcp.area.set("AXSelectedChildren", selection as CFArray)
            _ = fcp.area.set("AXFocused", kCFBooleanTrue)
        }
        if changed == 0 { return targets.count == 1 ? "The title is already quoted." : "All \(targets.count) titles are already quoted." }
        return "Quoted \(changed) \(changed == 1 ? "title" : "titles")."
    }

    private func generatedTitles(_ fcp: FinalCut, source: TimelineClip, sourceID: String, existing: Set<TimelineClip.Key>) async throws -> [TimelineClip] {
        var fcp = fcp
        var unavailableSince: Date?
        let deadline = Date().addingTimeInterval(600)
        var previous = Set<TimelineClip.Key>()
        var stableSince = Date()
        var confirmedLanguage = false
        var lastProgress: Date?
        var sawProgress = false
        while Date() < deadline {
            try await pause(350)
            try fcp.checkFocus()
            if fcp.activeSheet != nil, !confirmedLanguage { confirmedLanguage = fcp.confirmLanguageIfShown() }
            if let sheet = fcp.activeSheet {
                if sheet.firstDescendant(depth:3, matching:{ $0.role == "AXProgressIndicator" }) != nil {
                    sawProgress = true
                    lastProgress = Date()
                }
                continue
            }
            if !fcp.isOpen {
                // AppKit may rebuild or temporarily hide the timeline while a sheet closes.
                if let refreshed = try? FinalCut() {
                    guard refreshed.projectName == fcp.projectName, refreshed.process.processIdentifier == fcp.process.processIdentifier else {
                        throw CaptionError("The active timeline changed during transcription.")
                    }
                    fcp = refreshed
                } else {
                    let firstMiss = unavailableSince ?? Date()
                    unavailableSince = firstMiss
                    if Date().timeIntervalSince(firstMiss) > 5 { throw CaptionError("The original timeline is unavailable.") }
                    continue
                }
            }
            unavailableSince = nil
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
        throw CaptionError("No new titles appeared. Check Final Cut’s speech result. Select a generated title and run Generate Quoted Captions again.")
    }
}
