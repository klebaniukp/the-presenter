import CoreGraphics
import Foundation
import Testing

@testable import OutputWindowKit

// Nothing here touches ScreenCaptureKit or asks for a permission: both are fakes.

private let native = PixelSize(width: 2560, height: 1440)

private func frame(
    at received: Double, latency: Double? = nil, size: PixelSize = native, complete: Bool = true
) -> CapturedFrame {
    CapturedFrame(
        complete: complete, received: received, size: complete ? size : nil,
        timing: latency.map { FrameTiming(shown: received, received: received, presented: received + $0) })
}

// MARK: Statistics

@Test func statisticsOfNoFrame() {
    let statistics = captureStatistics([], from: 100, to: 120)
    #expect(
        statistics
            == CaptureStatistics(
                completeFrames: 0, timedFrames: 0, framesPerSecond: 0, longestGap: 20, medianLatency: nil,
                p95Latency: nil))
}

@Test func statisticsOfOneTiming() {
    let statistics = captureStatistics([frame(at: 1, latency: 0.25)], from: 0, to: 2)
    #expect(statistics.completeFrames == 1)
    #expect(statistics.timedFrames == 1)
    #expect(statistics.framesPerSecond == 0.5)
    #expect(statistics.longestGap == 1)
    #expect(statistics.medianLatency == 0.25)
    #expect(statistics.p95Latency == 0.25)
}

@Test func statisticsOfAHundredTimings() throws {
    // 1 to 100 ms, not in order.
    let frames = (0..<100).map { frame(at: Double($0) / 100, latency: Double(($0 * 37) % 100 + 1) / 1000) }
    let statistics = captureStatistics(frames, from: 0, to: 1)
    #expect(statistics.timedFrames == 100)
    #expect(abs(try #require(statistics.medianLatency) - 0.0505) < 1e-9)
    #expect(abs(try #require(statistics.p95Latency) - 0.095) < 1e-9)
}

@Test func aFrameWithoutATimingCountsAsAFrameOnly() {
    let statistics = captureStatistics([frame(at: 1, latency: 0.25), frame(at: 2)], from: 0, to: 4)
    #expect(statistics.completeFrames == 2)
    #expect(statistics.timedFrames == 1)
    #expect(statistics.medianLatency == 0.25)
}

/// Idle frames with a made-up timing: they must not count, fill a gap or move a latency.
@Test func idleFramesAreIgnored() {
    let complete = [frame(at: 1, latency: 0.25), frame(at: 5, latency: 0.25)]
    let idle = [2.0, 3, 4, 6, 7].map { frame(at: $0, latency: 4, complete: false) }
    let statistics = captureStatistics(complete + idle, from: 0, to: 8)
    #expect(statistics == captureStatistics(complete, from: 0, to: 8))
    #expect(statistics.completeFrames == 2)
    #expect(statistics.longestGap == 4)
    #expect(statistics.medianLatency == 0.25)
    #expect(statistics.p95Latency == 0.25)
}

/// Frame times in a measurement from 0 to `end`: the gap before the first frame, between two, after the
/// last one, and frames in no order.
@Test(arguments: [
    ([3.0, 3.5, 4], 4.5, 3.0),
    ([0.5, 3.5, 4], 4.5, 3.0),
    ([0.5, 1, 1.5], 4.5, 3.0),
    ([3.0, 1, 2], 4.0, 1.0),
])
func theLongestGapIncludesTheStartAndTheEnd(received: [Double], end: Double, expected: Double) {
    #expect(captureStatistics(received.map { frame(at: $0) }, from: 0, to: end).longestGap == expected)
}

@Test func machTicksBecomeSeconds() {
    #expect(machSeconds(24_000_000, numerator: 125, denominator: 3) == 1)
    #expect(machSeconds(1_500_000_000, numerator: 1, denominator: 1) == 1.5)
    // Years of uptime: the product does not fit in 64 bits.
    #expect(abs(machSeconds(1 << 60, numerator: 125, denominator: 3) / 4.8038e10 - 1) < 0.001)
}

// MARK: Permission

private final class FakePermission: CapturePermission {
    var allowed: Bool
    /// What a request leads to.
    let afterRequest: Bool
    private(set) var requests = 0

    init(allowed: Bool, afterRequest: Bool? = nil) {
        self.allowed = allowed
        self.afterRequest = afterRequest ?? allowed
    }

    func preflight() -> Bool { allowed }
    func request() {
        requests += 1
        allowed = afterRequest
    }
}

private struct Gate {
    var status: Int32 = -1
    var bodies = 0
    var sinks: [FakeSink] = []
    var said: [String] = []
}

@MainActor
private func gate(_ permission: FakePermission, ask: Bool) throws -> Gate {
    var gate = Gate()
    gate.status = try withCapturePermission(
        permission, ask: ask, say: { gate.said.append($0) },
        makeRun: {
            let sink = FakeSink()
            gate.sinks.append(sink)
            return try Run(rows: ["16"], condition: Condition(name: ""), sink: sink, say: { _ in })
        },
        then: { _ in
            // Stands for everything that touches the stream.
            gate.bodies += 1
            return 0
        })
    return gate
}

@MainActor
@Test func withoutPermissionTheStreamIsNeverReached() throws {
    let permission = FakePermission(allowed: false)
    let result = try gate(permission, ask: false)
    #expect(result.status == 3)
    #expect(result.bodies == 0)
    #expect(result.sinks.isEmpty)
    #expect(permission.requests == 0)
}

@MainActor
@Test func withPermissionNothingIsAskedOrRecorded() throws {
    let permission = FakePermission(allowed: true)
    let result = try gate(permission, ask: false)
    #expect(result.status == 0)
    #expect(result.bodies == 1)
    #expect(result.sinks.isEmpty)
    #expect(permission.requests == 0)
}

@MainActor
@Test(arguments: [(false, false), (false, true), (true, true)])
func askingWritesRow16InARunOfItsOwn(before: Bool, after: Bool) throws {
    let permission = FakePermission(allowed: before, afterRequest: after)
    let result = try gate(permission, ask: true)
    #expect(permission.requests == 1)
    #expect(result.status == (after ? 0 : 3))
    #expect(result.bodies == (after ? 1 : 0))
    let records = try #require(result.sinks.first).records
    #expect(result.sinks.count == 1)
    #expect(records.allSatisfy { $0.row == "16" && $0.condition == Condition(name: "") })
    let results = records.filter { $0.tool != nil }
    #expect(results.map(\.tool) == [after])
    #expect(results.first?.numbers == ["before": before ? 1 : 0, "after": after ? 1 : 0])
    #expect(result.said.contains { $0.contains("note 16 --run run-1") })
    #expect(verdict(row: "16", condition: Condition(name: ""), records: records) == (after ? .ask : .no))
}

// MARK: The window [C7]

@MainActor
private func captureSession(
    _ world: World, output: CaptureOutput, seconds: Int = 60, sink: FakeSink = FakeSink()
) throws -> OutputSession {
    try OutputSession(
        target: target.uuid, limit: try #require(TimeLimit(seconds: seconds)),
        purpose: .measuring(.accessory, records: provenExits), size: output.size, terminalPID: terminalPID,
        surroundings: world.surroundings,
        makeRun: {
            try Run(
                rows: ["13K", "14K", "15K"],
                condition: Condition(name: "accessory/\(output.rawValue)", level: 5001), sink: sink, say: { _ in })
        })
}

@MainActor
@Test(arguments: [
    (
        Display(id: 1, uuid: "uuid-A", bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), mirrored: false),
        CGRect(x: 1560, y: 860, width: 960, height: 540)
    ),
    (
        Display(id: 1, uuid: "uuid-A", bounds: CGRect(x: -1280, y: 200, width: 1280, height: 720), mirrored: false),
        CGRect(x: -680, y: 520, width: 640, height: 360)
    ),
    // One direction only is small, and odd.
    (
        Display(id: 1, uuid: "uuid-A", bounds: CGRect(x: 0, y: 0, width: 3000, height: 901), mirrored: false),
        CGRect(x: 2000, y: 411, width: 960, height: 450)
    ),
])
func theCornerStaysInsideTheTarget(display: Display, expected: CGRect) throws {
    let session = try captureSession(World(), output: .window)
    let frame = session.frame(on: display)
    #expect(frame == expected)
    #expect(display.bounds.contains(frame))
}

@MainActor
@Test func theCoverOutputFillsTheDisplay() throws {
    #expect(try captureSession(World(), output: .cover).frame(on: target) == target.bounds)
}

/// Terminal is nowhere near the corner; any overlap with the target still refuses.
@MainActor
@Test(arguments: CaptureOutput.allCases)
func terminalOnTheTargetIsRefused(output: CaptureOutput) {
    let world = World()
    world.others = [
        Window(id: 1, pid: terminalPID, layer: 0, bounds: CGRect(x: 0, y: 40, width: 400, height: 300), alpha: 1)
    ]
    #expect(throws: SessionRefusal.unsafe(.terminalOnTarget)) { try captureSession(world, output: output) }
    #expect(world.window == nil)
}

// MARK: Visibility

private let ourFrame = CGRect(x: 1560, y: 860, width: 960, height: 540)

private func window(_ id: Int, _ bounds: CGRect, alpha: Double = 1) -> Window {
    Window(id: id, pid: id == 9 ? ourPID : enginePID, layer: 0, bounds: bounds, alpha: alpha)
}

@Test(arguments: [
    ([window(9, ourFrame), window(50, target.bounds)], true),
    ([window(50, CGRect(x: 2500, y: 1380, width: 100, height: 100)), window(9, ourFrame)], false),
    ([window(50, target.bounds), window(9, ourFrame)], false),
    // Elsewhere on the display, and only touching an edge.
    ([window(50, CGRect(x: 0, y: 0, width: 2560, height: 25)), window(9, ourFrame)], true),
    ([window(50, CGRect(x: 1460, y: 860, width: 100, height: 540)), window(9, ourFrame)], true),
    ([window(50, target.bounds, alpha: 0), window(9, ourFrame)], true),
    ([window(9, ourFrame, alpha: 0)], false),
    ([window(50, target.bounds)], false),
])
func thePictureIsVisibleOnlyWithNothingAboveIt(windows: [Window], expected: Bool) {
    #expect(pictureVisible(ours: 9, windows: windows) == expected)
}

// MARK: Pass rules [C11]

private func outcomes(
    _ frames: [CapturedFrame], to end: Double = 1, samples: Int = 400, hidden: Int = 0
) -> [Outcome] {
    captureOutcomes(frames, from: 0, to: end, native: native, samples: samples, hidden: hidden)
}

@Test(arguments: [(2.0, true), (2.001, false)])
func row13AllowsAGapOfOneSecond(second: Double, passes: Bool) {
    let delivery = outcomes([frame(at: 1), frame(at: second)], to: second)[0]
    #expect(delivery.tool == passes)
    #expect(delivery.numbers["frames"] == 2)
}

@Test func row13FailsWithoutAnyFrameAndNeedsNoVisiblePicture() {
    #expect(outcomes([], to: 20)[0].tool == false)
    #expect(outcomes([frame(at: 0.5)], samples: 400, hidden: 400)[0].tool == true)
}

@Test(arguments: [(0.05, true), (0.0501, false)])
func row14ComparesTheMedianWithItsLimit(latency: Double, passes: Bool) throws {
    // Shown at 0, so that the difference is exactly the latency.
    let result = outcomes([frame(at: 0, latency: latency)])[1]
    let median = try #require(result.numbers[Record.medianMsKey])
    #expect(result.tool == passes)
    #expect(abs(median - latency * 1000) < 1e-6)
}

/// Samples, hidden samples, latency of the one frame.
@Test(arguments: [
    (400, 1, 0.02), (400, 400, 0.02), (0, 0, 0.02),
    // No timing, and two clocks that do not fit.
    (400, 0, nil), (400, 0, -0.5), (400, 0, 7000.0),
])
func row14IsNotMeasured(samples: Int, hidden: Int, latency: Double?) {
    let result = outcomes([frame(at: 0.5, latency: latency)], samples: samples, hidden: hidden)[1]
    #expect(result.tool == nil)
    #expect(result.note.hasPrefix("not measured"))
}

@Test func row15NeedsTheNativeSizeInEveryFrame() {
    let small = PixelSize(width: 1280, height: 720)
    #expect(outcomes([frame(at: 0.5)])[2].tool == true)
    let wrong = outcomes([frame(at: 0.2), frame(at: 0.5, size: small)])[2]
    #expect(wrong.tool == false)
    #expect(wrong.numbers == ["width": 1280, "height": 720, "nativeWidth": 2560, "nativeHeight": 1440])
    #expect(outcomes([frame(at: 0.5, complete: false)])[2].tool == nil)
}

// MARK: Saved frames

@Test func framesGoIntoTheGivenFolderUnderTheRunId() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "output-window-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = try RunLog(directory: directory, command: "capture")
    let files = frameFiles(in: directory, run: log.id)
    for file in [files.first, files.last] {
        #expect(file.deletingLastPathComponent().path == directory.path)
        #expect(file.lastPathComponent.wholeMatch(of: /\d{8}-\d{6}-\d{3}-\d+-capture-(first|last)\.png/) != nil)
    }
    #expect(files.first != files.last)
}

// MARK: The run

private let framesDirectory = URL(filePath: "/made-up/runs", directoryHint: .isDirectory)

private struct StreamFailed: Error {}

/// A frame every `interval` seconds since the last `reset`, each presented `latency` later.
@MainActor
private final class FakeStream: CaptureStream {
    private let world: World
    var failure: String?
    var startFails = false
    var interval = 0.1
    var latency = 0.02
    private(set) var startedWindow: Int?
    private(set) var startedAt = 0.0
    private(set) var stops = 0
    private(set) var saved: [URL] = []
    private var since = 0.0
    private var frames: [CapturedFrame]?

    init(world: World) { self.world = world }

    var now: Double { world.steady }

    func start(windowID: Int, _ permit: CapturePermit) async throws -> PixelSize {
        startedWindow = windowID
        startedAt = now
        if startFails { throw StreamFailed() }
        return native
    }

    func reset() { since = now }

    func stop() -> [CapturedFrame] {
        stops += 1
        if let frames { return frames }
        let made = stride(from: since + interval / 2, to: now, by: interval).map { frame(at: $0, latency: latency) }
        frames = made
        return made
    }

    func save(first: URL, last: URL) throws -> Bool {
        saved = [first, last]
        return true
    }
}

@MainActor
private func permit() throws -> CapturePermit {
    var permit: CapturePermit?
    _ = try withCapturePermission(
        FakePermission(allowed: true), ask: false, say: { _ in },
        makeRun: { try Run(rows: ["16"], condition: Condition(name: ""), sink: FakeSink(), say: { _ in }) },
        then: {
            permit = $0
            return 0
        })
    return try #require(permit)
}

private struct Captured {
    let world: World
    let stream: FakeStream
    let records: [Record]

    /// The results of rows 13, 14 and 15.
    var results: [Bool?] {
        ["13K", "14K", "15K"].map { row in records.first { $0.row == row && $0.tool != nil }?.tool }
    }
    func note(_ row: String) -> String { records.last { $0.row == row }?.note ?? "" }
}

/// Starts a `capture` with a show that appears after 1 s, unless `script` says otherwise.
@MainActor
private func captured(
    _ output: CaptureOutput = .window, showLayer: Int = 0, showStarts: Bool = true,
    script: @MainActor (World, FakeStream) -> Void = { _, _ in }
) async throws -> Captured {
    let world = World()
    let stream = FakeStream(world: world)
    let sink = FakeSink()
    if showStarts { world.at(1) { world.others.append(engineShow(layer: showLayer)) } }
    script(world, stream)
    let session = try captureSession(world, output: output, sink: sink)
    let permit = try permit()
    try await measure(session) {
        try await capture(
            $0, engine: .keynote, enginePID: enginePID, level: 5001, permit: permit, stream: stream,
            framesIn: framesDirectory)
    }
    return Captured(world: world, stream: stream, records: sink.records)
}

@MainActor
@Test(arguments: CaptureOutput.allCases)
func aWholeRunGivesThreeResultsAndTwoFrames(output: CaptureOutput) async throws {
    let run = try await captured(output)
    #expect(run.results == [true, true, true])
    #expect(run.stream.startedWindow == 50)
    #expect(run.stream.stops >= 1)
    // Ten seconds without a window of ours, after the show was found.
    #expect(run.stream.startedAt >= 11)
    #expect(run.world.window?.frame == (output == .window ? ourFrame : target.bounds))
    #expect(run.world.window?.level == 5001)
    #expect(run.world.window?.isOnScreen == false)
    #expect(run.world.count("close") == 1)
    #expect(run.stream.saved.map(\.lastPathComponent) == ["run-1-first.png", "run-1-last.png"])
    #expect(run.stream.saved.allSatisfy { $0.deletingLastPathComponent().path == framesDirectory.path })
    // 20 s of frames, 10 a second.
    let frames = run.records.first { $0.row == "13K" && $0.tool != nil }?.numbers["frames"] ?? 0
    #expect(abs(frames - 200) <= 1)
}

@MainActor
@Test func aShowAboveOurLevelLeavesTheLatencyUnmeasured() async throws {
    let run = try await captured(showLayer: 6000)
    #expect(run.results == [true, nil, true])
    #expect(run.note("14K").hasPrefix("not measured"))
}

@MainActor
@Test func oneHiddenSampleLeavesTheLatencyUnmeasured() async throws {
    let run = try await captured { world, _ in
        let banner = Window(id: 60, pid: 700, layer: 6000, bounds: CGRect(x: 2400, y: 1300, width: 160, height: 90), alpha: 1)
        world.at(20) { world.others.append(banner) }
        world.at(20.04) { world.others.removeAll { $0.id == 60 } }
    }
    #expect(run.results == [true, nil, true])
    #expect(run.records.first { $0.row == "14K" && $0.numbers["hiddenSamples"] != nil }?.numbers["hiddenSamples"] == 1)
}

@MainActor
@Test func aWindowElsewhereOnTheDisplayDoesNotHideThePicture() async throws {
    let run = try await captured { world, _ in
        world.others.append(
            Window(id: 60, pid: 700, layer: 6000, bounds: CGRect(x: 0, y: 0, width: 2560, height: 25), alpha: 1))
    }
    #expect(run.results == [true, true, true])
}

/// The show and a maximised editor are on the target when the command starts; nothing new appears [C9].
@MainActor
@Test func aShowThatIsAlreadyRunningIsNotCaptured() async throws {
    let run = try await captured(showStarts: false) { world, _ in
        world.others += [engineShow(layer: 0, id: 70), engineShow(layer: 0, id: 71)]
    }
    #expect(run.results == [nil, nil, nil])
    #expect(run.note("13K") == "not measured: no show appeared")
    #expect(run.world.window == nil)
    #expect(run.stream.startedWindow == nil)
}

@MainActor
@Test func anExitWhileTheOwnerFindsTheSlideMakesNoWindow() async throws {
    let run = try await captured { world, _ in world.at(5) { world.hotKey?() } }
    #expect(run.results == [nil, nil, nil])
    #expect(run.note("15K") == "not measured: ended by key")
    #expect(run.world.window == nil)
    #expect(run.stream.startedWindow == nil)
}

enum Interruption: String, CaseIterable, Sendable {
    case exit, timeLimit, showGone, displayGone, streamStopped

    var reason: String {
        switch self {
        case .exit: "ended by mouse"
        case .timeLimit: "ended by time"
        case .showGone: "the show disappeared"
        case .displayGone: "the display went away"
        case .streamStopped: "the stream stopped with error -3821"
        }
    }
}

@MainActor
@Test(arguments: Interruption.allCases)
func aRunCutShortInTheTwentySecondsHasNoResult(interruption: Interruption) async throws {
    let run = try await captured { world, stream in
        world.at(20) {
            switch interruption {
            case .exit: world.doubleClick?()
            // As if the time of day had moved on.
            case .timeLimit: world.wallOffset = 3600
            case .showGone: world.others = [terminalAway]
            case .displayGone: world.connected = [second]
            case .streamStopped: stream.failure = interruption.reason
            }
        }
    }
    #expect(run.results == [nil, nil, nil])
    for row in ["13K", "14K", "15K"] { #expect(run.note(row) == "not measured: \(interruption.reason)") }
    #expect(run.world.time < 21)
    #expect(run.stream.stops >= 1)
    #expect(run.stream.saved.isEmpty)
    #expect(run.world.window?.isOnScreen == false)
    #expect(run.world.count("close") == 1)
}

@MainActor
@Test func aStreamThatDoesNotStartNeverShowsTheWindow() async throws {
    let world = World()
    let stream = FakeStream(world: world)
    stream.startFails = true
    let sink = FakeSink()
    world.at(1) { world.others.append(engineShow(layer: 0)) }
    let session = try captureSession(world, output: .window, sink: sink)
    let permit = try permit()
    await #expect(throws: StreamFailed.self) {
        try await measure(session) {
            try await capture(
                $0, engine: .keynote, enginePID: enginePID, level: 5001, permit: permit, stream: stream,
                framesIn: framesDirectory)
        }
    }
    #expect(world.count("front") == 0)
    #expect(world.count("close") == 1)
    #expect(sink.records.filter { $0.note.hasPrefix("not measured") }.map(\.row) == ["13K", "14K", "15K"])
}
