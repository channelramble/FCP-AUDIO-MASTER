import Foundation

/// Measures stretches of any sound or movie file with the helper's own meter. For checking an export.
///
/// Build: swiftc -parse-as-library -O Helper/Sources/{SoundReader,MixLevels}.swift Tools/Measure.swift -o /tmp/measure
/// Usage: measure <file> <name> <start seconds> <seconds> [<name> <start> <seconds> …]
///        measure <file> --list <list.tsv>     one stretch per line: name, start, seconds, then anything else
/// Prints one line per stretch: the level of its louder moments, its floor, and its highest, trimmed and
/// sustained peaks, in dBFS. With a list, the list's other columns are printed after them.
@main struct Measure {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count >= 3 else { print("Usage: measure <file> <name> <start> <seconds> … | measure <file> --list <list.tsv>"); exit(2) }
        let url = URL(fileURLWithPath: arguments[0])
        var rows = [(name: String, start: Double, seconds: Double, rest: [String])]()
        if arguments[1] == "--list" {
            guard let text = try? String(contentsOfFile: arguments[2], encoding: .utf8) else { print("Could not read \(arguments[2])"); exit(1) }
            for line in text.split(separator: "\n").dropFirst() {
                let parts = line.components(separatedBy: "\t")
                guard parts.count >= 3, let start = Double(parts[1]), let seconds = Double(parts[2]) else { continue }
                rows.append((parts[0], start, seconds, Array(parts.dropFirst(3))))
            }
            print("name\tstart\tloud\tfloor\tpeak\ttrimmed\tsustained\t" + (text.split(separator: "\n").first?.components(separatedBy: "\t").dropFirst(3).joined(separator: "\t") ?? ""))
        } else {
            var index = 1
            while index + 2 < arguments.count {
                if let start = Double(arguments[index + 1]), let seconds = Double(arguments[index + 2]) { rows.append((arguments[index], start, seconds, [])) }
                index += 3
            }
        }
        for row in rows {
            if let levels = await LevelMeter.levels(of: url, from: row.start, duration: row.seconds) {
                print(String(format: "%@\t%.3f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t", row.name, row.start, levels.loud, levels.floor, levels.peak, levels.trimmedPeak, levels.guardedPeak) + row.rest.joined(separator: "\t"))
            } else {
                print("\(row.name)\t\(row.start)\tno sound")
            }
        }
    }
}
