import AppKit

enum CaptionAction { case selection, existing }

/// AX identities last for this Final Cut session. A second press can recheck the
/// same titles without guessing which overlapping clip owns a subtitle.
struct RecentCaptions {
    let project: String
    let source: TimelineClip
    let titles: [TimelineClip]

    func matches(source clip: TimelineClip, in fcp: FinalCut) -> [TimelineClip]? {
        guard fcp.projectName == project, clip.key == source.key, CFEqual(source.element, clip.element) else { return nil }
        var current: [TimelineClip] = []
        for saved in titles {
            let title = TimelineClip(saved.element)
            guard title.isOutline, title.start == saved.start, title.end == saved.end else { return nil }
            current.append(title)
        }
        return current
    }
}

@MainActor
final class CaptionWorkflow {
    private var recent: RecentCaptions?
    let status: (String) -> Void

    init(status: @escaping (String) -> Void) { self.status = status }

    func run(_ action: CaptionAction) async throws -> String {
        let fcp = try FinalCut()
        let selection = fcp.selected
        var targets: [TimelineClip]
        var sourceToRestore: TimelineClip?
        if action == .existing {
            targets = fcp.titles().filter(\.isOutline)
            guard !targets.isEmpty else { throw CaptionError("This timeline has no generated SF Outline titles to quote.") }
        } else {
            let clips = selection.map(TimelineClip.init)
            guard !clips.isEmpty else { throw CaptionError("Click the body of a speaking clip in your timeline, then press ⇧⌘J.") }
            if clips.allSatisfy(\.isOutline) {
                targets = clips
            } else {
                guard clips.count == 1, let source = clips.first, !source.isTitle,
                      source.element.role == "AXLayoutItem", !source.start.isEmpty, !source.end.isEmpty else {
                    throw CaptionError("Select one speaking clip, or select generated SF Outline titles.")
                }
                sourceToRestore = source
                if let previous = recent?.matches(source:source, in:fcp) {
                    targets = previous
                } else {
                    let existing = Set(fcp.titles().map(\.key))
                    try fcp.select(source.element)
                    try fcp.generate()
                    status("Transcribing the selected clip…")
                    targets = try await generatedTitles(fcp, source:source, existing:existing)
                }
            }
        }

        try fcp.showInspector()
        var changed = 0
        // Writing changes the automatic clip name. Keep the original selection for
        // restoration when it remains valid and avoid using the edited name as identity.
        for (index, entry) in targets.enumerated() {
            try await fcp.waitForProject()
            var target = entry
            if target.element.role != "AXLayoutItem" {
                let matches = fcp.titles().filter { $0.key == entry.key }
                guard matches.count == 1 else { throw CaptionError("The title list changed. Use Quote Existing Titles to finish.") }
                target = matches[0]
            }
            status("Quoting title \(index + 1) of \(targets.count)…")
            if try await fcp.quote(target) { changed += 1 }
        }

        try await fcp.waitForProject()
        if let source = sourceToRestore, source.element.role == "AXLayoutItem" {
            recent = RecentCaptions(project:fcp.projectName, source:source, titles:targets)
            try fcp.select(source.element)
        } else if !selection.isEmpty && selection.allSatisfy({ $0.role == "AXLayoutItem" }) {
            _ = fcp.area.set("AXSelectedChildren", selection as CFArray)
        }
        if changed == 0 { return targets.count == 1 ? "The title is already quoted." : "All \(targets.count) titles are already quoted." }
        return "Quoted \(changed) \(changed == 1 ? "title" : "titles")."
    }

    private func generatedTitles(_ fcp: FinalCut, source: TimelineClip, existing: Set<TimelineClip.Key>) async throws -> [TimelineClip] {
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
                throw CaptionError("Final Cut finished without adding new titles. Check the clip’s speech and the default subtitle.")
            }
            if keys != previous {
                previous = keys
                stableSince = Date()
            } else if !keys.isEmpty && Date().timeIntervalSince(stableSince) >= 1.4 {
                let outline = added.filter(\.isOutline)
                guard !outline.isEmpty else {
                    throw CaptionError("Set SF Outline as Final Cut’s default subtitle, then generate captions on a fresh clip.")
                }
                return outline
            }
        }
        throw CaptionError("No new titles appeared. Check Final Cut’s speech result. You can quote generated titles from the quotation-mark menu.")
    }
}
