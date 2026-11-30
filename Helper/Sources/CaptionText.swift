import Foundation

/// Returns ordinary, editable title text. FCP may deliver a styled phrase with multiple lines.
func quotedCaption(_ original: String) -> String {
    let body = original.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { return original }
    let marks: Set<Character> = ["\"", "“", "”"]
    let hasOpening = body.first.map(marks.contains) ?? false
    let hasClosing = body.last.map(marks.contains) ?? false
    guard body.contains(where: { !marks.contains($0) }) else { return original }
    if hasOpening && hasClosing {
        return "\"" + String(body.dropFirst().dropLast()) + "\""
    }
    // A balanced quotation at the edge can be dialogue inside the caption.
    let unmatched = body.filter(marks.contains).count % 2 == 1
    if unmatched && hasOpening { return "\"" + String(body.dropFirst()) + "\"" }
    if unmatched && hasClosing { return "\"" + String(body.dropLast()) + "\"" }
    return "\"" + body + "\""
}

/// Final Cut can show the first line alone as the timeline name of a multiline title.
func captionMatchesTimelineName(_ text: String, name: String) -> Bool {
    let suffix = " - SF Outline"
    guard name.hasSuffix(suffix) else { return name == "SF Outline" }
    func display(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    let label = display(String(name.dropLast(suffix.count)))
    let body = display(text)
    let firstLine = text.components(separatedBy: .newlines).first.map(display) ?? ""
    if label == body || label == firstLine { return true }
    let shortened = label.hasSuffix("…") ? String(label.dropLast()) : label
    return shortened.count >= 24 && body.hasPrefix(shortened)
}
