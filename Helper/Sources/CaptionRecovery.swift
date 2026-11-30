import CryptoKit
import Foundation

/// Store fingerprints locally so a transcription can finish after Final Cut reopens.
/// Length prefixes keep field boundaries distinct. The saved data contains no transcript.
func captionFingerprint(_ fields: String...) -> String {
    var bytes = Data()
    for field in fields {
        let part = Data(field.utf8)
        var size = UInt64(part.count).bigEndian
        withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
        bytes.append(part)
    }
    return Data(SHA256.hash(data: bytes)).base64EncodedString()
}

struct CaptionReceipt: Codable {
    let project: String
    let source: String
    let before: Set<String>
    var titles: Set<String> = []
    var finished = false
    var updated = Date()

    func candidates(from current: Set<String>) -> Set<String> {
        titles.isEmpty ? current.subtracting(before) : current.intersection(titles)
    }
}

final class CaptionRecovery {
    private let defaults: UserDefaults
    private let preference = "captionReceipts.v1"
    private(set) var receipts: [String: CaptionReceipt]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        receipts = defaults.data(forKey: preference).flatMap {
            try? JSONDecoder().decode([String: CaptionReceipt].self, from: $0)
        } ?? [:]
    }

    func save(_ value: CaptionReceipt) {
        var receipt = value
        receipt.updated = Date()
        receipts[receipt.source] = receipt
        // Keep outstanding work plus a bounded history for repeat presses.
        let history = receipts.values.filter(\.finished).sorted { $0.updated > $1.updated }
        for old in history.dropFirst(128) { receipts.removeValue(forKey: old.source) }
        if let data = try? JSONEncoder().encode(receipts) { defaults.set(data, forKey: preference) }
    }

    func discard(_ source: String) {
        guard receipts.removeValue(forKey: source) != nil else { return }
        if let data = try? JSONEncoder().encode(receipts) { defaults.set(data, forKey: preference) }
    }
}
