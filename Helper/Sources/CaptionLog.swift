import Foundation

/// A plain record of when each caption was asked for and how long each step took, in
/// ~/Library/Logs/FCP Audio Master.log. When captions are slow or do not start, this says where the time went.
enum CaptionLog {
    private static let file = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/FCP Audio Master.log")
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()
    private static var last = Date()

    static func note(_ text: String) {
        let now = Date()
        let line = "\(stamp.string(from: now))  +\(String(format: "%5.2f", now.timeIntervalSince(last))) s  \(text)\n"
        last = now
        // Kept small: past 300 KB the older half goes.
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 300_000,
           let old = try? Data(contentsOf: file) {
            try? old.suffix(150_000).write(to: file)
        }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(line.utf8).write(to: file)
        }
    }
}
