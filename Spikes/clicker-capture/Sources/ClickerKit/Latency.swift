/// Milliseconds between two readings of the mach clock. `numer / denom` is its timebase in nanoseconds
/// per tick (125 / 3 on Apple Silicon). Negative if `end` is before `start`.
public func milliseconds(from start: UInt64, to end: UInt64, numer: UInt32, denom: UInt32) -> Double {
    let ticks = end >= start ? Double(end - start) : -Double(start - end)
    return ticks * Double(numer) / Double(denom) / 1_000_000
}

public struct Latency: Equatable, Sendable {
    public let median, p95, maximum: Double
}

/// Nil without values. The 95th percentile is the smallest value that 95 % of the values do not exceed.
public func latency(_ values: [Double]) -> Latency? {
    let sorted = values.sorted()
    guard let maximum = sorted.last else { return nil }
    let count = sorted.count
    let median = (sorted[(count - 1) / 2] + sorted[count / 2]) / 2
    return Latency(median: median, p95: sorted[(count * 95 + 99) / 100 - 1], maximum: maximum)
}
