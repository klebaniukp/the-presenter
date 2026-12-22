import Foundation

/// One command: `reply` is the time from send to reply, or to the failure.
public struct Sample: Sendable {
    public let command: String
    public let reply: Duration
    public let failure: AEFailure?

    public init(command: String, reply: Duration, failure: AEFailure? = nil) {
        self.command = command
        self.reply = reply
        self.failure = failure
    }
}

public struct Measured: Sendable {
    public let sentAt: ContinuousClock.Instant
    public let result: Result<AEValue, AEFailure>
    public let sample: Sample
}

extension EventSending {
    /// Sends the event exactly once and times it. A timed-out command is never repeated: the app may
    /// still execute it, and a second Next would skip a slide. Read the position instead.
    public func measure(_ event: AppleEvent, timeout: Duration = DefaultTimeout.command) -> Measured {
        let sentAt = ContinuousClock.now
        let result = Result { () throws(AEFailure) in try send(event, timeout: timeout) }
        let reply = ContinuousClock.now - sentAt
        var failure: AEFailure?
        if case .failure(let error) = result { failure = error }
        return Measured(
            sentAt: sentAt, result: result, sample: Sample(command: event.name, reply: reply, failure: failure))
    }
}

/// Polls until the condition holds. Returns the time since `start` (pass `Measured.sentAt` for the effect
/// lag), or nil if nothing changed within `timeout`, which counts from this call.
/// The condition is always checked at least once. Do not call it on the main thread of an app.
public func waitUntil(
    since start: ContinuousClock.Instant = .now, poll: Duration = .milliseconds(10),
    timeout: Duration = .seconds(2), _ condition: () -> Bool
) -> Duration? {
    let deadline = ContinuousClock.now + timeout
    while true {
        if condition() { return ContinuousClock.now - start }
        let left = deadline - ContinuousClock.now
        guard left > .zero else { return nil }
        Thread.sleep(forTimeInterval: min(poll, left).seconds)
    }
}

/// Statistics over successful samples only. With no successes every duration is zero.
public struct Stats: Equatable, Sendable {
    /// `n` counts the successes the durations come from; failures are counted apart.
    public let n, failures: Int
    public let min, median, p95, max: Duration

    public init(_ samples: [Sample]) {
        self.init(durations: samples.filter { $0.failure == nil }.map(\.reply),
                  failures: samples.count { $0.failure != nil })
    }

    /// For effect lags; a lag of "no change" counts as a failure.
    public init(durations: [Duration], failures: Int = 0) {
        let sorted = durations.sorted()
        n = sorted.count
        self.failures = failures
        min = sorted.first ?? .zero
        max = sorted.last ?? .zero
        median = sorted.isEmpty ? .zero : (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
        p95 = sorted.isEmpty ? .zero : sorted[(n * 95 + 99) / 100 - 1]  // nearest rank
    }

    /// For the "Numbers" column.
    public var summary: String {
        let failed = failures > 0 ? ", \(failures) failed" : ""
        guard n > 0 else { return "no successful samples" + failed }
        func ms(_ duration: Duration) -> String {
            String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), duration.milliseconds)
        }
        return "n=\(n), min \(ms(min)) / median \(ms(median)) / p95 \(ms(p95)) / max \(ms(max)) ms" + failed
    }
}

extension Duration {
    public var seconds: Double { self / .seconds(1) }
    public var milliseconds: Double { self / .milliseconds(1) }
}
