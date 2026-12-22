import Testing

@testable import ClickerKit

@Test func noValuesNoStatistics() {
    #expect(latency([]) == nil)
}

@Test(arguments: [([Double], Latency)]([
    ([7.0], Latency(median: 7, p95: 7, maximum: 7)),
    ((1...100).reversed().map(Double.init), Latency(median: 50.5, p95: 95, maximum: 100)),
    ([3, 1, 2], Latency(median: 2, p95: 3, maximum: 3)),
    ((1...20).map(Double.init), Latency(median: 10.5, p95: 19, maximum: 20)),
]))
func statistics(values: [Double], expected: Latency) {
    #expect(latency(values) == expected)
}

@Test(arguments: [
    (UInt64(0), UInt64(24_000), 1.0),
    (1_000, 1_000, 0),
    (24_000, 0, -1),
    (0, 3, 0.000125),
])
func machTicksToMilliseconds(start: UInt64, end: UInt64, expected: Double) {
    #expect(milliseconds(from: start, to: end, numer: 125, denom: 3) == expected)
}
