import Foundation

/// Fixed-capacity ring buffer.
struct RingBuffer<Element> {
    private var storage: [Element]
    private var head = 0
    private(set) var count = 0
    let capacity: Int

    init(capacity: Int, fill: Element) {
        self.capacity = max(1, capacity)
        storage = Array(repeating: fill, count: self.capacity)
    }

    mutating func append(_ value: Element) {
        storage[(head + count) % capacity] = value
        if count < capacity {
            count += 1
        } else {
            head = (head + 1) % capacity
        }
    }

    subscript(index: Int) -> Element { storage[(head + index) % capacity] }

    var last: Element? { count > 0 ? self[count - 1] : nil }
}

/// Time-aligned history of every flattened metric (all series share the same timestamps).
final class HistoryStore {
    let capacity: Int
    private(set) var times: RingBuffer<Double>
    private var series: [String: RingBuffer<Float>] = [:]

    init(capacity: Int) {
        self.capacity = capacity
        times = RingBuffer(capacity: capacity, fill: 0)
    }

    var count: Int { times.count }
    var latestTime: Double? { times.last }

    func append(time: Double, metrics: [String: Double]) {
        let previousCount = times.count
        times.append(time)
        for key in metrics.keys where series[key] == nil {
            var buffer = RingBuffer<Float>(capacity: capacity, fill: .nan)
            for _ in 0..<previousCount { buffer.append(.nan) }
            series[key] = buffer
        }
        for key in series.keys {
            let value = metrics[key].map { Float($0) } ?? .nan
            series[key]!.append(value)
        }
    }

    func clear() {
        times = RingBuffer(capacity: capacity, fill: 0)
        series.removeAll()
    }

    func has(_ key: String) -> Bool { series[key] != nil }

    /// Whether `key` has a value anywhere in the trailing `window`. Charts leave out a series that was recorded once
    /// (before the helper connected, say) but not in the time they show, instead of listing it as "–".
    func hasValues(_ key: String, window: TimeInterval) -> Bool {
        guard let buffer = series[key] else { return false }
        return (startIndex(window: window)..<buffer.count).contains { buffer[$0].isFinite }
    }

    /// Index of the first sample to draw for the trailing `window` seconds: the first one inside it, plus the one just
    /// before it when that one is recent. Plots clip to the window, so their line then reaches the left edge instead of
    /// starting up to one sampling interval inside it (and flickering there with timer jitter). A sample from before a
    /// sleep gap is not pulled in.
    func startIndex(window: TimeInterval) -> Int {
        guard let latest = times.last else { return 0 }
        let cutoff = latest - window
        var lo = 0, hi = times.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] < cutoff { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, cutoff - times[lo - 1] <= 10 { return lo - 1 }
        return lo
    }

    func timeSlice(window: TimeInterval) -> [Double] {
        let start = startIndex(window: window)
        return (start..<times.count).map { times[$0] }
    }

    func values(_ key: String, window: TimeInterval) -> [Double] {
        let start = startIndex(window: window)
        guard let buffer = series[key] else { return Array(repeating: .nan, count: times.count - start) }
        return (start..<buffer.count).map { Double(buffer[$0]) }
    }

    func lastValues(_ key: String, count n: Int) -> [Double] {
        guard let buffer = series[key] else { return [] }
        let start = max(0, buffer.count - n)
        return (start..<buffer.count).map { Double(buffer[$0]) }
    }
}

struct SensorStat {
    var min: Double
    var max: Double
    var sum: Double
    var count: Int
    var average: Double { count > 0 ? sum / Double(count) : 0 }

    init(_ value: Double) {
        min = value
        max = value
        sum = value
        count = 1
    }

    mutating func add(_ value: Double) {
        min = Swift.min(min, value)
        max = Swift.max(max, value)
        sum += value
        count += 1
    }
}
