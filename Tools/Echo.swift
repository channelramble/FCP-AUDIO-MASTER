import Foundation

/// Says how echoey sound files are: the phrase endings found in each and the middle fall 100, 150 and 200 ms after them,
/// then the same for all the files together and the Voice Isolation Amount that would be chosen.
/// Build: swiftc -O -parse-as-library Helper/Sources/{SoundReader,MixEcho}.swift Tools/Echo.swift -o /tmp/echo
/// Usage: echo <file> …
@main struct EchoTool {
    static func main() async {
        var all = EchoReading()
        for path in CommandLine.arguments.dropFirst() {
            let reading = await EchoMeter.reading(of: URL(fileURLWithPath: path))
            all = all + reading
            let name = (path as NSString).lastPathComponent
            guard reading.endings.count >= 3 else { print("\(name)\t\(reading.endings.count)\ttalk \(Int(reading.talk)) of \(Int(reading.seconds)) s"); continue }
            let falls = (0..<3).map { step in EchoReading.median(reading.endings.map { $0[step] }) }
            print("\(name)\t\(reading.endings.count)\t" + falls.map { String(format: "%.0f", $0) }.joined(separator: "\t") + "\ttalk \(Int(reading.talk)) of \(Int(reading.seconds)) s")
        }
        guard !all.endings.isEmpty else { print("ALL\t0"); return }
        let falls = (0..<3).map { step in EchoReading.median(all.endings.map { $0[step] }) }
        print("ALL\t\(all.endings.count)\t" + falls.map { String(format: "%.1f", $0) }.joined(separator: "\t") + "\t\(EchoPlanner.verdict(all))")
    }
}
