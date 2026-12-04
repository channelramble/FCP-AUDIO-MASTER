import Foundation

/// A clip's volume over time, the way Final Cut stores it: a flat level, or points it moves between in straight lines.
///
/// Final Cut keeps this as a small XML document in the clip's `audioLevelChannelData`. Times are seconds into the
/// clip's media. Levels are plain gain, where 1 is 0 dB and 4, the most Final Cut allows, is +12 dB.
struct VolumeCurve: Equatable {
    struct Point: Equatable {
        /// Seconds into the media file.
        var time: Double
        /// Decibels.
        var level: Double
    }

    /// The level when there are no points.
    var level = 0.0
    /// Points in time order. Before the first and after the last, the level holds.
    var points = [Point]()

    var isFlat: Bool { points.isEmpty }

    /// The level at one moment.
    func level(at time: Double) -> Double {
        guard let first = points.first, let last = points.last else { return level }
        if time <= first.time { return first.level }
        if time >= last.time { return last.level }
        for index in 1..<points.count where time <= points[index].time {
            let a = points[index - 1], b = points[index]
            guard b.time > a.time else { return b.level }
            // Final Cut moves in a straight line of gain, not of decibels.
            let share = (time - a.time) / (b.time - a.time)
            return Self.decibels(Self.gain(a.level) + (Self.gain(b.level) - Self.gain(a.level)) * share)
        }
        return last.level
    }

    static func gain(_ decibels: Double) -> Double { decibels <= -96 ? 0 : pow(10, decibels / 20) }
    static func decibels(_ gain: Double) -> Double { gain > 0 ? max(-96, 20 * log10(gain)) : -96 }

    // MARK: Reading

    /// Reads the Volume parameter out of a clip's level document. Nil when the document has none.
    init?(document: String) {
        guard let parameter = document.range(of: "<parameter name=\"Volume\""),
              let open = document.range(of: "<curve", range: parameter.upperBound..<document.endIndex),
              let tagEnd = document.range(of: ">", range: open.upperBound..<document.endIndex) else { return nil }
        let tag = String(document[open.lowerBound..<tagEnd.upperBound])
        if let value = Self.attribute("value", in: tag).flatMap(Double.init) { level = Self.decibels(value) }
        guard !tag.hasSuffix("/>"), let close = document.range(of: "</curve>", range: tagEnd.upperBound..<document.endIndex) else { return }
        var rest = document[tagEnd.upperBound..<close.lowerBound]
        while let start = rest.range(of: "<keypoint"), let end = rest.range(of: "</keypoint>", range: start.upperBound..<rest.endIndex) {
            let body = rest[start.upperBound..<end.lowerBound]
            if let time = Self.element("time", in: body), let value = Self.element("value", in: body).flatMap({ Double($0) }) {
                // A time is written as "value timescale flags epoch".
                let parts = time.split(separator: " ").compactMap { Double($0) }
                if parts.count >= 2, parts[1] > 0 { points.append(Point(time: parts[0] / parts[1], level: Self.decibels(value))) }
            }
            rest = rest[end.upperBound...]
        }
        points.sort { $0.time < $1.time }
    }

    init(level: Double = 0, points: [Point] = []) {
        self.level = level
        self.points = points
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let key = tag.range(of: " \(name)=\""), let end = tag.range(of: "\"", range: key.upperBound..<tag.endIndex) else { return nil }
        return String(tag[key.upperBound..<end.lowerBound])
    }

    private static func element(_ name: String, in text: Substring) -> String? {
        guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }

    // MARK: Writing

    /// The `<curve>` element for this volume.
    var element: String {
        func number(_ value: Double) -> String { String(format: "%.15g", value) }
        let flat = number(Self.gain(points.first?.level ?? level))
        guard !points.isEmpty else { return "<curve type=\"1\" default=\"1\" value=\"\(flat)\"/>" }
        var lines = ["<curve type=\"1\" default=\"1\" value=\"\(flat)\" round=\"0\">", "\t\t<numberOfKeypoints>\(points.count)</numberOfKeypoints>", "\t\t<min>0</min>", "\t\t<max>4</max>"]
        for (index, point) in points.enumerated() {
            // Each point carries handles a third of the way to its neighbours, flat, as Final Cut writes them.
            let before = index > 0 ? (point.time - points[index - 1].time) / 3 : nil
            let after = index + 1 < points.count ? (points[index + 1].time - point.time) / 3 : before
            lines.append("\t\t<keypoint interpolation=\"1\" flags=\"0\">")
            lines.append("\t\t\t<time>\(Int((point.time * 48_000).rounded())) 48000 1 0</time>")
            lines.append("\t\t\t<value>\(number(min(4, Self.gain(point.level))))</value>")
            if let before { lines += ["\t\t\t<inputTangentTime>\(number(-before))</inputTangentTime>", "\t\t\t<inputTangentValue>0</inputTangentValue>"] }
            if let after { lines += ["\t\t\t<outputTangentTime>\(number(after))</outputTangentTime>", "\t\t\t<outputTangentValue>0</outputTangentValue>"] }
            lines.append("\t\t</keypoint>")
        }
        lines.append("\t</curve>")
        return lines.joined(separator: "\n")
    }

    /// A clip's level document with its Volume parameter replaced by this volume. Nil when the document has no Volume parameter.
    func written(into document: String) -> String? {
        guard let parameter = document.range(of: "<parameter name=\"Volume\""),
              let open = document.range(of: "<curve", range: parameter.upperBound..<document.endIndex),
              let tagEnd = document.range(of: ">", range: open.upperBound..<document.endIndex) else { return nil }
        var end = tagEnd.upperBound
        if !document[open.lowerBound..<tagEnd.upperBound].hasSuffix("/>") {
            guard let close = document.range(of: "</curve>", range: tagEnd.upperBound..<document.endIndex) else { return nil }
            end = close.upperBound
        }
        return document.replacingCharacters(in: open.lowerBound..<end, with: element)
    }
}
