import Foundation
import Testing
@testable import EngineKit

private func samples(_ milliseconds: [Int]) -> [Sample] {
    milliseconds.map { Sample(command: "show next", reply: .milliseconds($0)) }
}

@Test(arguments: [
    ([], 0, 0, 0, 0),
    ([7], 7, 7, 7, 7),
    ([30, 10], 10, 20, 30, 30),
    (Array((1...20).reversed()).map { $0 * 10 }, 10, 105, 190, 200),
] as [([Int], Int, Int, Int, Int)])
func statistics(input: [Int], min: Int, median: Int, p95: Int, max: Int) {
    let stats = Stats(samples(input))
    #expect(stats.n == input.count)
    #expect(stats.failures == 0)
    #expect(stats.min == .milliseconds(min))
    #expect(stats.median == .milliseconds(median))
    #expect(stats.p95 == .milliseconds(p95))
    #expect(stats.max == .milliseconds(max))
}

@Test func failuresAreCountedButNotTimed() {
    let timedOut = Sample(command: "show next", reply: .seconds(2), failure: AEFailure(code: -1712))
    let stats = Stats(samples([10, 20]) + [timedOut])
    #expect(stats.max == .milliseconds(20))
    #expect(stats.summary == "n=2, min 10.0 / median 15.0 / p95 20.0 / max 20.0 ms, 1 failed")
    #expect(Stats([timedOut]).summary == "no successful samples, 1 failed")
}

@Test func waitUntilReportsTimeSinceStart() throws {
    var checks = 0
    let start = ContinuousClock.now - .milliseconds(500)
    let lag = waitUntil(since: start, poll: .milliseconds(1), timeout: .seconds(5)) {
        checks += 1
        return checks == 3
    }
    #expect(try #require(lag) >= .milliseconds(500))
    #expect(checks == 3)
}

@Test(arguments: [Duration.zero, .milliseconds(20)])
func waitUntilGivesUp(timeout: Duration) {
    var checks = 0
    #expect(waitUntil(poll: .milliseconds(5), timeout: timeout) { checks += 1; return false } == nil)
    #expect(checks >= 1)
}
