import Foundation

/// A separate opt-in for the single-clip command. Never inherit an Editing Assistant provider from an earlier cut.
enum CaptionReviewer: String, CaseIterable {
    case off, chatGPT, claude

    var title: String {
        switch self {
        case .off: return "Off — this Mac only"
        case .chatGPT: return "GPT-6.3 Astra · Ultra"
        case .claude: return "Claude Opus 5.6 · Max"
        }
    }

    static var saved: Self {
        get { UserDefaults.standard.string(forKey: "captionReviewer").flatMap(Self.init(rawValue:)) ?? .off }
        set {
            if newValue == .off { UserDefaults.standard.removeObject(forKey: "captionReviewer") }
            else { UserDefaults.standard.set(newValue.rawValue, forKey: "captionReviewer") }
        }
    }

    /// Local titles own all the timing and layout. No model can add or drop a title, extend it, or reach outside the clip.
    static func applying(_ fixes: [Int: String], to titles: [CaptionTitle]) -> [CaptionTitle] {
        var result = titles
        for (index, text) in fixes where titles.indices.contains(index) {
            let original = titles[index].text
            let line = text.split(whereSeparator: \.isWhitespace).map { CaptionBuilder.written(String($0)) }.joined(separator: " ")
            let quoted = CaptionBuilder.quoted(line)
            guard quoted.count > 2, quoted.count <= max(original.count + 8, original.count * 5 / 4),
                  quoted.count <= max(original.count, CaptionBuilder.maxCharacters + 5),
                  !quoted.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { continue }
            result[index].text = quoted
        }
        return result
    }
}

/// Do not put arbitrary text from a provider in a notice or log.
protocol CaptionReviewProblem: Error {
    var localReason: String { get }
}
