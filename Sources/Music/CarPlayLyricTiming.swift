import Foundation

enum CarPlayLyricTiming {
    static let range = -5_000...5_000
    static let step = 250
    static func clamped(_ milliseconds: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, milliseconds))
    }
    static func queryTime(_ playbackPosition: TimeInterval, offset: Int) -> TimeInterval {
        playbackPosition - Double(clamped(offset)) / 1_000
    }
}

/// Buffer only observed strings: a live rolling feed has no future cues.
struct CarPlayRollingLyricHistory {
    private struct Entry {
        let time: TimeInterval
        let text: String
    }
    private var entries: [Entry] = []

    mutating func reset() { entries.removeAll() }

    mutating func append(_ text: String, at time: TimeInterval) {
        guard entries.last?.text != text else { return }
        if let last = entries.last, time < last.time { reset() }
        entries.append(Entry(time: time, text: text))
        prune(at: time)
    }

    mutating func prune(at time: TimeInterval) {
        let cutoff = time - Double(CarPlayLyricTiming.range.upperBound) / 1_000
        // Keep the newest line at/before cutoff even if that line has lasted longer than the buffer.
        if let index = entries.lastIndex(where: { $0.time <= cutoff }), index > 0 {
            entries.removeFirst(index)
        }
        if entries.count > 128 { entries.removeFirst(entries.count - 128) }
    }

    func line(at time: TimeInterval, offset: Int) -> String {
        let delayedTime = CarPlayLyricTiming.queryTime(time, offset: max(0, offset))
        return entries.last { $0.time <= delayedTime }?.text ?? ""
    }
}
