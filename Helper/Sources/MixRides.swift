import Foundation

/// One stretch of sound inside a clip, between two pauses. Times are seconds from the start of the clip.
struct Stretch: Equatable {
    var start: Double
    var end: Double
    var seconds: Double { end - start }
}

/// A run of stretches that share one volume.
struct Ride: Equatable {
    var start: Double
    var end: Double
    /// Clip volume over this run, in decibels.
    var volume: Double
}

/// Evens out a clip that has quiet parts and loud parts, by giving each part a volume of its own.
///
/// One volume for a whole clip cannot do this: set for the loud part, the quiet part stays quiet. So the clip is
/// split at its pauses, each stretch is measured and decided as if it were a clip cut out on its own, and the clip's
/// volume then moves from one level to the next inside the pauses, where the change cannot be heard.
enum RidePlanner {
    /// A gap in the sound this long, or longer, is a pause.
    static let pause = 0.35
    /// Sound shorter than this between two pauses is a click or a breath, not a stretch.
    static let shortest = 0.5
    /// Neighbouring stretches whose volumes differ by no more than this share one volume.
    static let together = 2.0
    /// A stretch shorter than this, a word or two, does not get a higher volume than what comes before it:
    /// raising single words makes the level jump about. It still gets a lower one when it is loud.
    static let brief = 1.5
    /// A clip is only evened out when its parts would end this far apart, or more, on one volume.
    static let worthwhile = 4.0
    /// The volume moves over this much of a pause at most, in its middle.
    static let ramp = 0.3

    /// The stretches of sound in a clip, from the level of each twentieth of a second.
    /// `loud` and `floor` are the clip's own measured levels: sound is whatever stands clear of the floor.
    static func stretches(windows: [Float], loud: Double, floor: Double) -> [Stretch] {
        guard !windows.isEmpty else { return [] }
        let step = ClipLevels.window
        // Clear of the noise, but never so high that a quiet voice counts as a pause.
        let threshold = Float(min(max(floor + 6, -60), loud - 10))
        let gap = Int((pause / step).rounded())
        var found = [Stretch]()
        var first: Int?, last = 0, quiet = 0
        for (index, level) in windows.enumerated() {
            if level > threshold {
                if first == nil { first = index }
                last = index
                quiet = 0
            } else if let begun = first {
                quiet += 1
                if quiet >= gap {
                    found.append(Stretch(start: Double(begun) * step, end: Double(last + 1) * step))
                    first = nil
                }
            }
        }
        if let begun = first { found.append(Stretch(start: Double(begun) * step, end: Double(last + 1) * step)) }
        return found.filter { $0.seconds >= shortest }
    }

    /// Runs of stretches that can share a volume, from the volume wanted for each stretch.
    /// A run takes the lowest volume of its stretches, so none of them is pushed past its own limit.
    static func rides(_ stretches: [Stretch], volumes: [Double]) -> [Ride] {
        // Each run with the lowest and highest volume its stretches wanted.
        var runs = [(ride: Ride, lowest: Double, highest: Double)]()
        for (stretch, volume) in zip(stretches, volumes) {
            if let last = runs.last, stretch.seconds < brief, volume > last.lowest {
                // A word or two that would take more: it rides along at the volume already there.
                runs[runs.count - 1].ride.end = stretch.end
            } else if let last = runs.last, max(last.highest, volume) - min(last.lowest, volume) <= together {
                runs[runs.count - 1].ride.end = stretch.end
                runs[runs.count - 1].lowest = min(last.lowest, volume)
                runs[runs.count - 1].highest = max(last.highest, volume)
                runs[runs.count - 1].ride.volume = runs[runs.count - 1].lowest
            } else {
                runs.append((Ride(start: stretch.start, end: stretch.end, volume: volume), volume, volume))
            }
        }
        // A move of a decibel or so between two runs is not worth a pair of keyframes. Such neighbours are joined,
        // as long as nothing in the joined run ends more than 3 dB under what it wanted.
        var index = 1
        while index < runs.count {
            let before = runs[index - 1], after = runs[index]
            let lowest = min(before.lowest, after.lowest), highest = max(before.highest, after.highest)
            if abs(before.ride.volume - after.ride.volume) < together, highest - lowest <= 3 {
                runs[index - 1] = (Ride(start: before.ride.start, end: after.ride.end, volume: lowest), lowest, highest)
                runs.remove(at: index)
                index = max(1, index - 1)
            } else {
                index += 1
            }
        }
        return runs.map(\.ride)
    }

    /// Whether giving the parts their own volumes is worth it: there is more than one run, and they differ enough.
    static func worthRiding(_ rides: [Ride]) -> Bool {
        guard rides.count > 1, let low = rides.map(\.volume).min(), let high = rides.map(\.volume).max() else { return false }
        return high - low >= worthwhile
    }

    /// The volume line for a set of rides. `origin` is the time, on the clip's own clock, at which the clip starts.
    /// The volume holds through each run and moves to the next one in the middle of the pause between them.
    static func curve(_ rides: [Ride], origin: Double) -> VolumeCurve {
        guard let first = rides.first else { return VolumeCurve() }
        guard rides.count > 1 else { return VolumeCurve(level: first.volume) }
        var points = [VolumeCurve.Point]()
        for index in 1..<rides.count {
            let before = rides[index - 1], after = rides[index]
            let gap = max(0, after.start - before.end)
            let half = min(ramp, gap * 0.8) / 2
            let middle = before.end + gap / 2
            points.append(VolumeCurve.Point(time: origin + middle - half, level: before.volume))
            points.append(VolumeCurve.Point(time: origin + max(middle + half, middle - half + 0.01), level: after.volume))
        }
        return VolumeCurve(level: first.volume, points: points)
    }
}
