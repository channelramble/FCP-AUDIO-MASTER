import AVFoundation
import Foundation

/// What was heard in one recording: its level over time, and its words with their places in the file.
struct EditHearing: Codable {
    struct Word: Codable { var t: String; var a: Double; var b: Double }
    /// Raised when the way of listening changes, so that nothing older is taken from the cache.
    static let version = 2
    let version: Int
    /// Levels in steps of half a dB over -100, which is finer than anything here asks for.
    let levels: Data
    let words: [Word]
    /// "whisper" or "apple": whose wording most of it is. "nobody" where nothing sounded.
    let by: String
    /// What of the file was listened to.
    let parts: [EditStretch]
    /// The language it was listened to in. In another one the same sound is other words.
    let language: String

    /// The levels and the words as an edit asks for them, at every recording. They are worked out once and shared: a talk of
    /// three hours with two cameras, switched four hundred times, took 12 seconds and two gigabytes otherwise.
    let sound: EditSound
    let spoken: [SpokenWord]

    private enum CodingKeys: String, CodingKey { case version, levels, words, by, parts, language }

    /// Whether it holds what a new edit needs. Another edit may use more of the same recording.
    func covers(_ wanted: [EditStretch]) -> Bool {
        wanted.allSatisfy { part in parts.contains { $0.start <= part.start + 0.05 && $0.end >= part.end - 0.05 } }
    }

    init(levels: [Float], words: [SpokenWord], by: String, parts: [EditStretch] = [], language: String = EditListener.language) {
        self.init(version: Self.version, levels: Data(levels.map { UInt8(max(0, min(255, (($0 + 100) * 2).rounded()))) }),
                  words: EditSound(levels: levels).settled(words).map { Word(t: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), a: ($0.start * 1000).rounded() / 1000, b: ($0.end * 1000).rounded() / 1000) },
                  by: by, parts: parts, language: language)
    }

    init(from decoder: Decoder) throws {
        let kept = try decoder.container(keyedBy: CodingKeys.self)
        self.init(version: try kept.decode(Int.self, forKey: .version), levels: try kept.decode(Data.self, forKey: .levels), words: try kept.decode([Word].self, forKey: .words),
                  by: try kept.decode(String.self, forKey: .by), parts: try kept.decode([EditStretch].self, forKey: .parts), language: try kept.decode(String.self, forKey: .language))
    }

    private init(version: Int, levels: Data, words: [Word], by: String, parts: [EditStretch], language: String) {
        (self.version, self.levels, self.words, self.by, self.parts, self.language) = (version, levels, words, by, parts, language)
        sound = EditSound(levels: levels.map { Float($0) / 2 - 100 })
        spoken = words.map { SpokenWord(text: $0.t, start: $0.a, end: $0.b) }
    }
}

/// Writes down everything said in the recordings of a shoot, false starts and all.
///
/// Two recognizers share the work, as for captions. Whisper is the better at the words, which decide the cut: whether two
/// lines are the same line said twice cannot be told from "this foam actually works". Apple's gives every word a time, which
/// Whisper does not do well. So the words are Whisper's and their times are Apple's, for the words both heard; the rest is
/// spread over the sound between those.
enum EditListener {
    /// Whisper tidies up: "So- so today we- today we've got" becomes "So today we've got". A cut needs to know about every
    /// try. Whisper goes on in the manner of the text it is given, so it is given one full of false starts. Tried on takes
    /// known word by word: without this text most broken-off starts were left out, with it nearly all were written.
    static let manner = "Okay, so, uh, yeah. What's going on, guys? So we're- so we're gonna, um, take a look at this. I don't know, man. Okay, wait, let me say that again."

    /// Apple's times for words run about an eighth of a second ahead of the sound (measured against the levels of 1,400 of
    /// the author's recordings).
    static let early = 0.12

    /// The language that is spoken, from the `language` setting.
    static var language: String { UserDefaults.standard.string(forKey: "language") ?? "en-US" }

    // MARK: Windows

    /// Divides the sound of a recording into windows for Whisper, which hears at most 30 seconds at a time. A window is a list
    /// of stretches played one after another, with silences longer than `keep` cut down to it: half an hour of film in which
    /// ten minutes are spoken takes the time of ten, and Whisper makes up fewer words where there are none.
    ///
    /// Sound without a pause for longer than a window is cut between two of Apple's `words`, as for captions
    /// (`SecondOpinion.pieces`), and there at the quietest spot: Apple can have missed a word, and one that is cut in two is
    /// heard by both sides or by neither.
    static func windows(_ runs: [EditStretch], words: [SpokenWord] = [], sound: EditSound? = nil, length: Double, longest: Double = 28, pad: Double = 0.2, keep: Double = 1) -> [[EditStretch]] {
        let room = longest - 2 * pad, reach = 0.3
        let whole = runs.flatMap { run -> [EditStretch] in
            guard run.length > room else { return [run] }
            let near = words.filter { $0.end > run.start && $0.start < run.end }
            var out = [EditStretch](), start = run.start
            for piece in SecondOpinion.pieces(near, from: run.start, to: run.end, longest: room - reach).dropLast() {
                let before = near.last { $0.end <= piece.end + 0.001 }?.end ?? run.start, after = near.first { $0.start >= piece.end - 0.001 }?.start ?? run.end
                let cut = sound?.quietest(from: max(before - 0.04, piece.end - reach), to: min(after + 0.04, piece.end + reach)) ?? piece.end
                out.append(EditStretch(start: start, end: cut))
                start = cut
            }
            return out + [EditStretch(start: start, end: run.end)]
        }
        // A little air on both sides, but never into the next one, or two windows would hear the same syllable.
        let runs = whole.indices.map { index in
            EditStretch(start: max(0, whole[index].start - pad, index > 0 ? (whole[index - 1].end + whole[index].start) / 2 : 0),
                        end: min(length, whole[index].end + pad, index + 1 < whole.count ? (whole[index].end + whole[index + 1].start) / 2 : length))
        }
        var out = [[EditStretch]](), current = [EditStretch](), filled = 0.0
        for run in runs {
            let start = run.start, end = run.end
            if let last = current.last {
                if start - last.end < keep {
                    let more = end - last.end
                    if filled + more <= longest { current[current.count - 1].end = end; filled += more; continue }
                } else if filled + keep + (end - start) <= longest {
                    let tail = min(last.end + keep / 2, start), head = max(start - keep / 2, tail)
                    filled += (tail - last.end) + (end - head)
                    current[current.count - 1].end = tail
                    current.append(EditStretch(start: head, end: end))
                    continue
                }
                out.append(current)
            }
            current = [EditStretch(start: start, end: end)]
            filled = end - start
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    // MARK: Words and times

    /// How alike two words are: 1 for the same, 0.6 for two that begin the same ("phone" and "phones"), else 0.
    private static func likeness(_ a: String, _ b: String) -> Float {
        if a == b { return 1 }
        guard a.count > 3, b.count > 3 else { return 0 }
        return a.hasPrefix(b) || b.hasPrefix(a) || a.prefix(4) == b.prefix(4) ? 0.6 : 0
    }

    /// Gives Whisper's words of one window their times. `heard` are Apple's words, their times already set right, and `sounds`
    /// the runs of sound. A word both heard has Apple's time. The others share the sound between their neighbours by their
    /// length, and never the silence. The words come one after the other and stay in their window.
    static func timed(_ texts: [String], beside heard: [SpokenWord], sounds: [EditStretch], in window: [EditStretch]) -> [SpokenWord] {
        guard let first = window.first, let last = window.last, !texts.isEmpty else { return [] }
        let low = first.start, high = last.end
        let theirs = heard.filter { $0.start >= low - 0.4 && $0.start <= high + 0.4 && !CaptionBuilder.plain($0.text).isEmpty }
        let sounds = sounds[EditSound.first(of: sounds) { $0.end > low }...].prefix { $0.start < high }
        let a = texts.map(CaptionBuilder.plain), b = theirs.map { CaptionBuilder.plain($0.text) }
        /// Which of Apple's words each of Whisper's is.
        var match = [Int?](repeating: nil, count: texts.count)
        if !b.isEmpty {
            var table = [[Float]](repeating: [Float](repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    var best = max(table[i + 1][j], table[i][j + 1])
                    let like = likeness(a[i], b[j])
                    if like > 0 { best = max(best, table[i + 1][j + 1] + like) }
                    table[i][j] = best
                }
            }
            var i = 0, j = 0
            while i < a.count, j < b.count {
                let like = likeness(a[i], b[j])
                if like > 0, abs(table[i][j] - (table[i + 1][j + 1] + like)) < 1e-4 { match[i] = j; i += 1; j += 1 }
                else if table[i + 1][j] >= table[i][j + 1] { i += 1 } else { j += 1 }
            }
        }
        // "It would- it would be nice." Whisper writes both tries, and Apple often hears only the second. When there is a sound
        // before it in which Apple heard no word, that is the first try, and the words both heard are those of the second.
        // Otherwise that sound would have no words and the line after it too many: 41 times in 226 of the author's recordings.
        let runs = sounds.reduce(into: [EditStretch]()) { runs, sound in
            if let last = runs.last, sound.start - last.end < 0.30 { runs[runs.count - 1].end = sound.end } else { runs.append(sound) }
        }
        /// Whether something sounds between one of Apple's words and the one before it that belongs to neither.
        func isWordless(before place: Int) -> Bool {
            func run(of word: SpokenWord) -> Int { EditSound.nearest((word.start + word.end) / 2, in: runs).index }
            let after = place > 0 ? run(of: theirs[place - 1]) + 1 : 0, until = run(of: theirs[place])
            return after < until && runs[after..<until].contains { min(high, $0.end) - max(low, $0.start) >= 0.15 }
        }
        var end = a.count
        while end > 0 {
            guard match[end - 1] == nil else { end -= 1; continue }
            let index = (match[..<end].lastIndex { $0 != nil } ?? -1) + 1
            // The words before the gap that are said again at its end.
            var same = 0
            while same < index, match[index - same - 1] != nil, a[index - same - 1] == a[end - same - 1] { same += 1 }
            guard same > 0, let first = match[index - same], isWordless(before: first) else { end = index; continue }
            for place in 1...same { match[end - place] = match[index - place] }
            for place in (index - same)..<(end - same) { match[place] = nil }
            end -= same
        }
        var times = [(start: Double, end: Double)?](repeating: nil, count: texts.count), clock = low
        for index in match.indices {
            guard let other = match[index] else { continue }
            let start = min(high, max(clock, theirs[other].start))
            clock = min(high, max(start, theirs[other].end))
            times[index] = (start, clock)
        }
        let weights = a.map { Double($0.count + 1) }
        var index = 0
        while index < texts.count {
            if times[index] != nil { index += 1; continue }
            var end = index
            while end < texts.count, times[end] == nil { end += 1 }
            var words = index..<end
            var from = index > 0 ? times[index - 1]!.end : low, to = end < texts.count ? times[end]!.start : high
            // Where Apple heard one word for several of Whisper's ("So- so" is "so") there is no time between the neighbours. They
            // share that of the word after them, or at the end that of the one before.
            if to - from < 0.05 * Double(words.count) {
                if end < texts.count { to = max(to, times[end]!.end); words = index..<(end + 1) } else if index > 0 { from = times[index - 1]!.start; words = (index - 1)..<end }
            }
            var parts = sounds.compactMap { run -> EditStretch? in
                let piece = EditStretch(start: max(from, run.start), end: min(to, run.end))
                return piece.length > 0.03 ? piece : nil
            }
            if parts.isEmpty { parts = [EditStretch(start: from, end: max(from, to))] }
            let whole = parts.reduce(0) { $0 + $1.length }, sum = weights[words].reduce(0, +)
            func place(_ share: Double) -> Double {
                var left = share * whole
                for part in parts { if left <= part.length { return part.start + left }; left -= part.length }
                return parts[parts.count - 1].end
            }
            var gone = 0.0
            for word in words {
                times[word] = (place(gone / sum), place((gone + weights[word]) / sum))
                gone += weights[word]
            }
            index = end
        }
        // Every word gets a little time of its own, forwards from the first, and at the end of the window backwards from the last.
        var words = texts.indices.map { SpokenWord(text: texts[$0], start: times[$0]!.start, end: times[$0]!.end) }
        let least = min(0.02, (high - low) / Double(texts.count))
        for index in words.indices {
            if index > 0 { words[index].start = max(words[index].start, words[index - 1].end) }
            words[index].end = max(words[index].end, words[index].start + least)
        }
        for index in words.indices.reversed() {
            words[index].end = min(words[index].end, index + 1 < words.count ? words[index + 1].start : high)
            words[index].start = min(words[index].start, words[index].end - least)
        }
        return words
    }

    // MARK: Listening

    /// A stretch of a file's sound as samples, and the second of the file it begins at.
    struct Take {
        var start: Double
        var samples: Data
    }

    /// The stretches of a file around some parts of it: `before` seconds before each and `after` seconds after it, on whole
    /// seconds, and as one where what lies between two is not worth leaving out.
    static func stretches(around parts: [EditStretch], before: Double, after: Double = 1) -> [EditStretch] {
        var out = [EditStretch]()
        for part in parts.sorted(by: { $0.start < $1.start }) {
            let start = part.start < 2 * before ? 0 : (part.start - before).rounded(.down)
            if let last = out.last, start - last.end < before { out[out.count - 1].end = max(last.end, part.end + after) } else { out.append(EditStretch(start: start, end: part.end + after)) }
        }
        return out
    }

    /// Reads what of a file is in the project, and twenty seconds before each part of it: Apple's recognizer goes by what was
    /// said before, and the quiet of the room is measured there too. Of three hours of which ten seconds are used, the
    /// rest is not read.
    static func read(_ media: URL, parts: [EditStretch]) async throws -> [Take] {
        var takes = [Take]()
        for part in stretches(around: parts, before: 20) { takes.append(Take(start: part.start, samples: try await Transcriber.extract(media, from: part.start, to: part.end, exact: true))) }
        return takes
    }

    /// How loud a file is over time, from its start. What was not read is nothing at all.
    static func levels(of takes: [Take]) -> [Float] {
        takes.reduce(into: [Float]()) { levels, take in
            levels += [Float](repeating: -100, count: max(0, Int((take.start / EditSound.step).rounded()) - levels.count)) + Transcriber.envelope(of: take.samples)
        }
    }

    /// Hears one recording. `parts` is what of its file is in the project; the rest is not listened to.
    ///
    /// `pause` is asked after every window how long to leave the Mac to the editor before the next one.
    static func hear(_ media: URL, parts: [EditStretch], language: String, whisper: Bool, pause: @Sendable (_ took: Double) -> Double = { _ in 0 }) async throws -> EditHearing {
        let takes = try await read(media, parts: parts), levels = levels(of: takes)
        // The sound track of a screen recording without a microphone, or of a camera that was set to none.
        guard levels.contains(where: { $0 > -96 }) else { throw CaptionError("There is no sound in \(media.lastPathComponent).") }
        let sound = EditSound(levels: levels)
        guard !sound.runs(least: 0.06).isEmpty else { return EditHearing(levels: levels, words: [], by: "nobody", parts: parts, language: language) }
        let locale = try await Transcriber.locale(for: language)
        var words = [SpokenWord]()
        for take in takes { words += CaptionBuilder.tidy(try await Transcriber.recognize(Transcriber.evened(take.samples), offset: take.start, locale: locale)) }
        return try await hear(takes, parts: parts, beside: words, language: language, whisper: whisper, pause: pause)
    }

    /// The second half of it: Whisper's turn. `words` is what Apple heard, as it gave it.
    static func hear(_ takes: [Take], parts: [EditStretch], beside words: [SpokenWord], language: String, whisper: Bool, pause: @Sendable (_ took: Double) -> Double = { _ in 0 }) async throws -> EditHearing {
        let levels = levels(of: takes), sound = EditSound(levels: levels)
        let apple = sound.settled(words.map { SpokenWord(text: $0.text, start: $0.start + early, end: $0.end + early, confidence: $0.confidence) })
        guard whisper else { return EditHearing(levels: levels, words: apple, by: "apple", parts: parts, language: language) }
        // Whisper gets everything that sounds, and what is said too quietly for that but was heard by Apple. Only what is in the
        // project, with a second on both sides: a part of ten seconds can lie in an hour of street.
        let near = stretches(around: parts, before: 1), faint = sound.faint(apple, beside: sound.runs()).map(\.stretch)
        let wanted = (sound.runs(least: 0.06) + faint).sorted { $0.start < $1.start }.flatMap { run in
            near[EditSound.first(of: near) { $0.end > run.start }...].prefix { $0.start < run.end }.map { EditStretch(start: max($0.start, run.start), end: min($0.end, run.end)) }
        }.filter { $0.length >= 0.06 - 1e-9 }
        let windows = windows(wanted, words: apple, sound: sound, length: takes.last.map { $0.start + Double($0.samples.count / 2) / Transcriber.rate } ?? 0)
        guard !windows.isEmpty else { return EditHearing(levels: levels, words: apple, by: "nobody", parts: parts, language: language) }
        // Each of Apple's words belongs to one window, the one its middle lies in or is nearest to.
        let all = windows.indices.flatMap { index in windows[index].map { (index, $0) } }, places = all.map(\.1)
        var theirs = [[SpokenWord]](repeating: [], count: windows.count)
        for word in apple {
            let place = EditSound.nearest((word.start + word.end) / 2, in: places)
            if place.away < 0.4 { theirs[all[place.index].0].append(word) }
        }
        // Finer than the phrases: for placing words, every little pause counts.
        let sounds = (sound.runs(join: 0.05, least: 0.03) + faint).sorted { $0.start < $1.start }
        var said = [SpokenWord](), answers = 0
        for (window, own) in zip(windows, theirs) {
            try Task.checkCancellation()
            let began = Date(), texts = await asked(takes, window: window, language: language)
            try Task.checkCancellation()
            guard let texts else { said += own; continue }
            answers += 1
            let rest = pause(Date().timeIntervalSince(began))
            if rest > 0 { try await Task.sleep(nanoseconds: UInt64(rest * 1e9)) }
            // Where Whisper hears nothing and Apple does, Apple's words stand. A line too many can be cut, one that is missing cannot.
            let isWrong = texts.isEmpty || isMadeUp(texts, beside: own.count, in: window.reduce(0) { $0 + $1.length })
            said += isWrong ? own : timed(texts, beside: own, sounds: sounds, in: window)
        }
        return EditHearing(levels: levels, words: said, by: 2 * answers >= windows.count ? "whisper" : "apple", parts: parts, language: language)
    }

    /// Whether Whisper made it up. `heard` is how many words Apple heard there.
    ///
    /// Nobody says six words in a second and keeps it up: in 391 windows of the author's footage there were five at most.
    /// Whisper can get caught in a word and write it a hundred times. Where Apple heard nothing, it hears "Thank you." in a door
    /// that shuts, and once it gave a sentence of its sample text back for a knock of a tenth of a second. In other languages it
    /// is known to sign for the subtitles it learned from: "Untertitel der Amara.org-Community".
    static func isMadeUp(_ texts: [String], beside heard: Int, in seconds: Double) -> Bool {
        let said = EditWords.plain(texts.joined(separator: " "))
        if Double(said.count) > 6 * seconds, said.count > 2 * heard { return true }
        guard heard == 0 else { return false }
        let line = said.joined(separator: " ")
        return SecondOpinion.phantoms.contains(line) || credits.contains(where: line.contains) || said.count > 2 && EditWords.common(said, EditWords.plain(manner)) == said.count
    }

    private static let credits = ["amara org", "untertitel", "vielen dank", "sous titr", "merci d'avoir regardé", "subtítulos", "sottotitoli", "legendas pela"]

    /// What Whisper hears in one window. Nil when it does not answer: that window keeps Apple's words.
    private static func asked(_ takes: [Take], window: [EditStretch], language: String) async -> [String]? {
        var piece = Data()
        for part in window {
            guard let take = takes.last(where: { $0.start < part.end }) else { continue }
            let first = max(0, Int((part.start - take.start) * Transcriber.rate)) * 2, end = min(take.samples.count, Int((part.end - take.start) * Transcriber.rate) * 2)
            if end > first { piece += take.samples.subdata(in: first..<end) }
        }
        // Whisper takes nothing shorter than a second.
        let least = Int(Transcriber.rate * 1.1) * 2
        if piece.count < least { piece += Data(count: least - piece.count) }
        // After it failed a few times it rests, and nothing is written down for it.
        WhisperServer.shared.warm(language: language)
        guard WhisperServer.shared.isRunning, let file = try? Transcriber.write(piece) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        for _ in 0..<2 where !Task.isCancelled {
            WhisperServer.shared.warm(language: language)
            let began = Date(), prompt = SecondOpinion.code(for: language) == "en" ? manner : nil
            let heard = await WhisperServer.shared.ready(within: 120) ? try? await WhisperServer.shared.hear(file, within: 120, prompt: prompt) : nil
            guard !Task.isCancelled else { return nil }
            WhisperServer.shared.note(answered: heard != nil)
            if let heard { return heard }
            // One that has died is worth a second try. One that takes minutes over half a minute of sound is not.
            if Date().timeIntervalSince(began) > 30 { return nil }
        }
        return nil
    }

    // MARK: Cache

    /// Where hearings are kept, so that a second run on the same footage takes no time. On this Mac only, a month at most.
    static var cache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("FCP Audio Master/heard", isDirectory: true)
    }

    /// What was heard before, unless it was in another language or another way.
    static func remembered(_ key: String, language: String = language, in folder: URL = cache) -> EditHearing? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(key + ".json")),
              let hearing = try? JSONDecoder().decode(EditHearing.self, from: data), hearing.version == EditHearing.version, hearing.language == language else { return nil }
        return hearing
    }

    static func remember(_ hearing: EditHearing, as key: String, in folder: URL = cache) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(hearing) { try? data.write(to: folder.appendingPathComponent(key + ".json"), options: .atomic) }
    }

    /// Forgets what was heard more than a month ago. What was only put down for a moment goes after a day. It stays behind when
    /// the helper is ended in the middle: sound for the recognizers, a hundred megabytes for every hour, and the folder with the
    /// transcript.
    static func tidy(_ folder: URL = cache, days: Double = 30, temporary: URL = Transcriber.folder) {
        func clean(_ folder: URL, days: Double, _ isOurs: (String) -> Bool) {
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where isOurs(file.lastPathComponent) {
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                if Date().timeIntervalSince(date) > days * 86400 { try? FileManager.default.removeItem(at: file) }
            }
        }
        clean(folder, days: days) { _ in true }
        // The helper names all of these alike. Nothing else in there is its own to remove.
        let ours = "fcp-audio-master-"
        clean(temporary, days: 1) { $0.hasPrefix(ours) && UUID(uuidString: String($0.dropFirst(ours.count).prefix(36))) != nil }
    }
}
