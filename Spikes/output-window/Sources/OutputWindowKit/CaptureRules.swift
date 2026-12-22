import CoreGraphics
import Foundation

/// Where the captured picture goes [C7]. Both are on the output display.
public enum CaptureOutput: String, CaseIterable, Sendable {
    case window, cover

    public var size: OutputSession.Size { self == .window ? .corner : .full }
}

// MARK: Permission (row 16)

/// Screen Recording. `preflight` never prompts; `request` does.
public protocol CapturePermission {
    func preflight() -> Bool
    func request()
}

/// Proof that Screen Recording was allowed. Only `withCapturePermission` makes one, and a
/// `CaptureStream` cannot be started without it.
public struct CapturePermit: Sendable {
    fileprivate init() {}
}

/// The exit code for a missing permission.
public let permissionMissingExit: Int32 = 3

/// Runs `body` only with the permission. `ask` requests it first and writes row 16 in a run of its own,
/// made by `makeRun`; without `ask` nothing can prompt.
@MainActor
public func withCapturePermission(
    _ permission: some CapturePermission, ask: Bool, say: (String) -> Void, makeRun: () throws -> Run,
    then body: (CapturePermit) throws -> Int32
) throws -> Int32 {
    var allowed = permission.preflight()
    if ask {
        let before = allowed
        let run = try makeRun()
        permission.request()
        allowed = permission.preflight()
        try run.finish(
            run.rows[0],
            Outcome(
                allowed, numbers: ["before": before ? 1 : 0, "after": allowed ? 1 : 0],
                note: before ? "allowed before the request, so no prompt is expected" : ""))
        say("Answer about the prompt:")
        for command in run.noteCommands { say("  \(command)") }
    }
    guard allowed else {
        say(
            ask
                ? "Screen Recording is still not allowed: allow it, restart Terminal, run again."
                : "Screen Recording permission is missing. Only `--ask` may request it.")
        return permissionMissingExit
    }
    return try body(CapturePermit())
}

// MARK: Frames

public struct PixelSize: Equatable, Sendable {
    public let width, height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// One frame the stream delivered. All times are on the clock of `CaptureStream.now`.
public struct CapturedFrame: Sendable {
    /// False for an idle, blank or suspended frame: no new picture. Such a frame counts for nothing.
    public let complete: Bool
    public let received: Double
    public let size: PixelSize?
    /// Nil until a display-link tick has followed the frame, and if the system gave no display time.
    public var timing: FrameTiming?

    public init(complete: Bool, received: Double, size: PixelSize? = nil, timing: FrameTiming? = nil) {
        self.complete = complete
        self.received = received
        self.size = size
        self.timing = timing
    }
}

/// A mach time in seconds; the ratio is `mach_timebase_info`, which gives nanoseconds per tick.
public func machSeconds(_ ticks: UInt64, numerator: UInt32, denominator: UInt32) -> Double {
    Double(ticks) * Double(numerator) / Double(denominator) / 1e9
}

public struct CaptureStatistics: Equatable, Sendable {
    public let completeFrames, timedFrames: Int
    public let framesPerSecond: Double
    /// The longest time without a complete frame, the start and the end of the measurement included.
    public let longestGap: Double
    /// `presented − shown`, in seconds. Nil without a timed frame.
    public let medianLatency, p95Latency: Double?
}

public func captureStatistics(_ frames: [CapturedFrame], from start: Double, to end: Double) -> CaptureStatistics {
    let complete = frames.filter(\.complete)
    let times = [start] + complete.map(\.received).sorted() + [end]
    let latencies = complete.compactMap { frame in frame.timing.map { $0.presented - $0.shown } }.sorted()
    let count = latencies.count
    return CaptureStatistics(
        completeFrames: complete.count, timedFrames: count,
        framesPerSecond: end > start ? Double(complete.count) / (end - start) : 0,
        longestGap: zip(times, times.dropFirst()).map { $1 - $0 }.max() ?? 0,
        medianLatency: count == 0 ? nil : (latencies[(count - 1) / 2] + latencies[count / 2]) / 2,
        // Nearest rank: the smallest value that at least 95 in 100 do not exceed.
        p95Latency: count == 0 ? nil : latencies[(count * 95 + 99) / 100 - 1])
}

// MARK: Visibility

/// Whether our window is on screen with nothing visible above any part of it. Windows elsewhere on the
/// display do not count, unlike in `stacking`.
public func pictureVisible(ours: Int, windows: [Window]) -> Bool {
    guard let index = windows.firstIndex(where: { $0.id == ours }), windows[index].alpha > 0 else { return false }
    let frame = windows[index].bounds
    return !windows[..<index].contains { above in
        let overlap = above.bounds.intersection(frame)
        return above.alpha > 0 && !overlap.isNull && !overlap.isEmpty
    }
}

// MARK: Pass rules (rows 13 to 15) [C11]

/// The longest time without a complete frame that passes row 13.
private let longestAllowedGap = 1.0
/// A median outside this range means the two times are not on one clock.
private let plausibleLatency = 0.0...5.0

/// The results of rows 13, 14 and 15, in that order. `hidden` counts the `samples` in which the picture
/// was not visible; `native` is the show window's size in pixels.
public func captureOutcomes(
    _ frames: [CapturedFrame], from start: Double, to end: Double, native: PixelSize, samples: Int, hidden: Int
) -> [Outcome] {
    let statistics = captureStatistics(frames, from: start, to: end)
    let delivery = Outcome(
        statistics.longestGap <= longestAllowedGap,
        numbers: [
            "frames": Double(statistics.completeFrames), "framesPerSecond": statistics.framesPerSecond,
            "longestGapMs": statistics.longestGap * 1000,
        ])

    // Frames nobody could see may never have been put on the display, so their times mean nothing.
    let latency: Outcome
    if samples == 0 || hidden > 0 {
        latency = Outcome(
            nil, numbers: ["samples": Double(samples), "hiddenSamples": Double(hidden)],
            note: "not measured: the picture was not visible in every sample")
    } else if let median = statistics.medianLatency, let p95 = statistics.p95Latency {
        if plausibleLatency.contains(median) {
            latency = Outcome(
                median * 1000 <= latencyLimitMs,
                numbers: [
                    Record.medianMsKey: median * 1000, "p95Ms": p95 * 1000,
                    "timedFrames": Double(statistics.timedFrames),
                ])
        } else {
            latency = Outcome(
                nil, numbers: [Record.medianMsKey: median * 1000],
                note: "not measured: the frame times do not fit one clock")
        }
    } else {
        latency = Outcome(nil, note: "not measured: no frame was timed")
    }

    let sizes = frames.compactMap { $0.complete ? $0.size : nil }
    let quality: Outcome
    if sizes.isEmpty {
        quality = Outcome(nil, note: "not measured: no complete frame")
    } else {
        let wrong = sizes.first { $0 != native }
        let shown = wrong ?? native
        quality = Outcome(
            wrong == nil,
            numbers: [
                "width": Double(shown.width), "height": Double(shown.height),
                "nativeWidth": Double(native.width), "nativeHeight": Double(native.height),
            ])
    }
    return [delivery, latency, quality]
}

/// Where a run saves its first and last frame. The names come from the run id alone, never from a deck.
public func frameFiles(in directory: URL, run: String) -> (first: URL, last: URL) {
    (directory.appending(path: "\(run)-first.png"), directory.appending(path: "\(run)-last.png"))
}
