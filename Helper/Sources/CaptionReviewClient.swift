import Foundation

extension CaptionReviewer {
    var agent: EditJudge.Agent? {
        switch self {
        case .off: return nil
        case .chatGPT: return .init(mind: .codex, model: "gpt-6.3-astra", effort: .ultra)
        case .claude: return .init(mind: .claude, model: "claude-opus-5-6", effort: .max)
        }
    }

    /// Only timed dialogue from the selected range goes into this request. No project, file, clip or path identifiers.
    func review(_ titles: [CaptionTitle], alternate: [CaptionTitle], frame: Double, within seconds: Double) async throws -> [Int: String] {
        guard let agent, !titles.isEmpty else { return [:] }
        let lines = titles.map { title in
            EditJudge.Line(recording: 0, second: Double(title.startFrame) * frame, text: String(title.text.dropFirst().dropLast()))
        }
        let other = alternate.map { title in
            "[\(String(format: "%.2f", Double(title.startFrame) * frame))] \(title.text)"
        }
        let context = other.isEmpty ? "One recording. The numbered captions are the only transcript." :
            "One recording. Another recognizer heard the SAME audio as follows, in seconds. This is alternative wording, never additional dialogue. Leave uncertain differences alone.\n" + other.joined(separator: "\n")
        try Task.checkCancellation()
        return try await EditJudge.proofread(agent, lines, transcript: context, fullEffort: true, within: seconds)
    }
}

/// A tool's raw diagnostic may contain dialogue, an account name or a path. Only these short
/// explanations can go in a caption notice or the shared caption log.
extension EditJudge.Trouble: CaptionReviewProblem {
    var localReason: String {
        switch kind {
        case .gone: return "Install \(mind.program) for AI review"
        case .start: return "\(mind.program) could not start"
        case .update: return "Update \(mind.program) for AI review"
        case .sign: return "Sign in to \(mind.program) for AI review"
        case .plan, .limit: return "\(mind.service) usage limit reached"
        case .credit: return "No \(mind.service) credit left"
        case .model: return "Selected AI model unavailable"
        case .busy: return "\(mind.service) is busy"
        case .offline: return "Could not reach \(mind.service)"
        case .long: return "Clip too long for AI review"
        case .late: return "AI review timed out"
        case .refusal: return "AI review declined"
        case .unread: return "Unusable AI reply"
        case .other: return "AI review unavailable"
        }
    }
}
