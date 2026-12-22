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
    _ world: World, output: CaptureOutput, seconds: Int = 60, sink: FakeSink = FakeSink(),
    said: Said = Said()
) throws -> OutputSession {
    try OutputSession(
        target: target.uuid, limit: try #require(TimeLimit(seconds: seconds)),
        purpose: .measuring(.accessory, records: provenExits), size: output.size, terminalPID: terminalPID,
        surroundings: world.surroundings,
        makeRun: {
            try Run(
                rows: ["13K", "14K", "15K"],
                condition: Condition(name: "accessory/\(output.rawValue)", level: 5001), sink: sink, say: said.add)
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
    _ frames: [CapturedFrame], to end: Double = 1, samples: Int = 400, hidden: Int = 0,
    size: PixelSize? = native, layerFailures: LayerFailures = .none
) -> [Outcome] {
    captureOutcomes(
        frames, from: 0, to: end, native: size, samples: samples, hidden: hidden, layerFailures: layerFailures)
}

/// Timed frames, all shown at 0 so that the difference is exactly the latency.
private func timed(_ count: Int, latency: Double?) -> [CapturedFrame] {
    Array(repeating: frame(at: 0, latency: latency), count: count)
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
    let result = outcomes(timed(150, latency: latency))[1]
    let median = try #require(result.numbers[Record.medianMsKey])
    #expect(result.tool == passes)
    #expect(abs(median - latency * 1000) < 1e-6)
}

/// Samples, hidden samples, latency of the frames.
@Test(arguments: [
    (400, 1, 0.02), (400, 400, 0.02), (0, 0, 0.02),
    // No timing, and two clocks that do not fit.
    (400, 0, nil), (400, 0, -0.5), (400, 0, 7000.0),
])
func row14IsNotMeasured(samples: Int, hidden: Int, latency: Double?) {
    let result = outcomes(timed(200, latency: latency), samples: samples, hidden: hidden)[1]
    #expect(result.tool == nil)
    #expect(result.note.hasPrefix("not measured"))
}

@Test(arguments: [(0, false), (1, false), (20, false), (149, false), (150, true), (1200, true)])
func row14NeedsEnoughTimedFrames(count: Int, measured: Bool) {
    // Untimed frames besides them do not help.
    let result = outcomes(timed(count, latency: 0.02) + timed(500, latency: nil))[1]
    #expect((result.tool != nil) == measured)
    #expect(result.numbers["timedFrames"] == Double(count))
    #expect(result.note.contains("fewer than 150") == !measured)
}

/// A clip at 15 frames a second on a 60 Hz stream: three idle frames after each complete one.
@Test func aClipAtFifteenFramesASecondIsEnough() {
    let frames = (0..<1200).map { frame(at: Double($0) / 60, latency: 0.02, complete: $0 % 4 == 0) }
    let results = outcomes(frames, to: 20)
    #expect(results[0].tool == true)
    #expect(results[1].tool == true)
    #expect(results[1].numbers["timedFrames"] == 300)
}

@Test func row14IsNotMeasuredWhenTheLayerFailed() {
    let result = outcomes(
        timed(300, latency: 0.02), layerFailures: LayerFailures(count: 3, first: "renderer error -1"))[1]
    #expect(result.tool == nil)
    #expect(result.note == "not measured: the display layer failed 3 times, first: renderer error -1")
    #expect(result.numbers["layerFailures"] == 3)
    #expect(result.numbers["timedFrames"] == 300)
}

/// The times of the last frames of a 20 s measurement, and what the note says.
@Test(arguments: [
    (Array(stride(from: 0.5, through: 9, by: 0.5)), "the picture stopped changing after 9 s (did the video end?)"),
    ([], "the picture stopped changing after 0 s (did the video end?)"),
    // A hole in the middle: it did not stop.
    ([0.5] + Array(stride(from: 5, through: 19.5, by: 0.5)), ""),
    (Array(stride(from: 0.5, through: 19.5, by: 0.5)), ""),
])
func row13SaysWhenThePictureStopped(received: [Double], note: String) {
    let delivery = outcomes(received.map { frame(at: $0) }, to: 20)[0]
    #expect(delivery.note == note)
    #expect(delivery.tool == (received.count == 39))
}

@Test func row15NeedsTheNativeSizeInEveryFrame() {
    let small = PixelSize(width: 1280, height: 720)
    #expect(outcomes([frame(at: 0.5)])[2].tool == true)
    let wrong = outcomes([frame(at: 0.2), frame(at: 0.5, size: small)])[2]
    #expect(wrong.tool == false)
    #expect(wrong.numbers == ["width": 1280, "height": 720, "nativeWidth": 2560, "nativeHeight": 1440])
    #expect(outcomes([frame(at: 0.5, complete: false)])[2].tool == nil)
    #expect(outcomes([frame(at: 0.5)], size: nil)[2].tool == nil)
}

// MARK: The display layer

private final class FakeLayer: FrameLayer {
    var failure: String?
    /// The next frame fails as it is handed over.
    var rejectsNext = false
    private(set) var taken: [Int] = []
    private(set) var flushes = 0

    func enqueue(_ frame: Int) {
        taken.append(frame)
        if rejectsNext {
            rejectsNext = false
            failure = "renderer error -1"
        }
    }
    func flush() {
        flushes += 1
        failure = nil
    }
}

private final class Said: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    var all: [String] { lock.withLock { texts } }
    func add(_ text: String) { lock.withLock { texts.append(text) } }
}

private func frameLog(_ layer: FakeLayer, said: Said = Said()) -> FrameLog<FakeLayer> {
    FrameLog(layer: layer, say: said.add)
}

/// Hands over frame `number` at that second, shown then too.
private func hand(_ log: FrameLog<FakeLayer>, _ number: Int) {
    log.receive(number, received: Double(number), shown: Double(number), size: native)
}

@Test func aFrameTheLayerRejectsGetsNoPresentedTime() {
    let layer = FakeLayer()
    let said = Said()
    let log = frameLog(layer, said: said)
    layer.rejectsNext = true
    hand(log, 1)
    // Found at once, not only by the next tick or frame.
    #expect(log.failures.count == 1)
    #expect(layer.flushes == 1)
    log.presented(at: 1.5)
    layer.rejectsNext = true
    hand(log, 2)
    hand(log, 3)
    log.presented(at: 3.5)
    let frames = log.close()
    #expect(frames.map { $0.timing?.presented } == [nil, nil, 3.5])
    #expect(frames.count { $0.complete } == 3)
    #expect(log.failures == LayerFailures(count: 2, first: "renderer error -1"))
    #expect(layer.flushes == 2)
    #expect(layer.taken == [1, 2, 3])
    // Only the first is printed.
    #expect(said.all.count == 1)
}

@Test func aFailureFoundBeforeStampingLeavesTheFramesUntimed() {
    let layer = FakeLayer()
    let log = frameLog(layer)
    hand(log, 1)
    layer.failure = "renderer error -2"
    log.presented(at: 1.5)
    #expect(log.failures.count == 1)
    #expect(layer.flushes == 1)
    #expect(log.close().map { $0.timing?.presented } == [nil])
}

@Test func aFailureFoundBeforeTheNextFrameIsCounted() {
    let layer = FakeLayer()
    let log = frameLog(layer)
    hand(log, 1)
    layer.failure = "renderer error -3"
    hand(log, 2)
    log.presented(at: 2.5)
    #expect(log.failures.count == 1)
    #expect(log.close().map { $0.timing?.presented } == [nil, 2.5])
}

@Test func aFailureAfterTheLastTickIsFoundAtTheEnd() {
    let layer = FakeLayer()
    let log = frameLog(layer)
    hand(log, 1)
    log.presented(at: 1.5)
    layer.failure = "renderer error -4"
    _ = log.close()
    _ = log.close()
    #expect(log.failures.count == 1)
}

@Test func aReportedFailureCountsAndOutlivesAReset() {
    let layer = FakeLayer()
    let log = frameLog(layer)
    log.failed("decode error -5")
    log.reset()
    #expect(log.failures == LayerFailures(count: 1, first: "decode error -5"))
    // After the end nothing is added.
    _ = log.close()
    #expect(log.receive(1, received: 1, shown: 1, size: native) == false)
    #expect(layer.taken.isEmpty)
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
    var layerFailures = LayerFailures.none
    var frameSize = native
    var failingSaves: Set<KeptFrame> = []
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

    func start(windowID: Int, _ permit: CapturePermit) async throws {
        startedWindow = windowID
        startedAt = now
        if startFails { throw StreamFailed() }
    }

    func reset() { since = now }

    func stop() -> [CapturedFrame] {
        stops += 1
        if let frames { return frames }
        let made = stride(from: since + interval / 2, to: now, by: interval)
            .map { frame(at: $0, latency: latency, size: frameSize) }
        frames = made
        return made
    }

    func save(_ frame: KeptFrame, to url: URL) throws -> Bool {
        if failingSaves.contains(frame) { throw StreamFailed() }
        saved.append(url)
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
    let said: [String]

    /// The results of rows 13, 14 and 15.
    var results: [Bool?] {
        ["13K", "14K", "15K"].map { row in records.first { $0.row == row && $0.tool != nil }?.tool }
    }
    func note(_ row: String) -> String { records.last { $0.row == row }?.note ?? "" }
}

/// Starts a `capture` with a show that appears after 1 s, unless `script` says otherwise.
@MainActor
private func captured(
    _ output: CaptureOutput = .window, showLayer: Int = 0, showStarts: Bool = true, scale: Double? = 1,
    script: @MainActor (World, FakeStream) -> Void = { _, _ in }
) async throws -> Captured {
    let world = World()
    let stream = FakeStream(world: world)
    let sink = FakeSink()
    if showStarts { world.at(1) { world.others.append(engineShow(layer: showLayer)) } }
    script(world, stream)
    let said = Said()
    let session = try captureSession(world, output: output, sink: sink, said: said)
    let permit = try permit()
    try await measure(session) {
        try await capture(
            $0, engine: .keynote, enginePID: enginePID, level: 5001, permit: permit, stream: stream,
            scale: scale, framesIn: framesDirectory)
    }
    return Captured(world: world, stream: stream, records: sink.records, said: said.all)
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

@MainActor
@Test func theOwnerIsToldToKeepTheVideoPlayingBeforeHeStartsTheShow() async throws {
    let run = try await captured()
    let video = try #require(run.said.firstIndex { $0.contains("at least 40 s") })
    let start = try #require(run.said.firstIndex { $0.contains("show now") })
    #expect(video < start)
}

/// The window list says 2560 × 1440 points: at 2 pixels a point, frames of 2560 × 1440 are half of it.
@MainActor
@Test(arguments: [(1.0, true), (2.0, false)])
func row15ComparesWithTheWindowListAndTheDisplayScale(scale: Double, passes: Bool) async throws {
    let run = try await captured(scale: scale)
    #expect(run.results[2] == passes)
    let numbers = run.records.first { $0.row == "15K" && $0.tool != nil }?.numbers
    #expect(numbers?["nativeWidth"] == 2560 * scale)
    #expect(numbers?["width"] == 2560)
}

@MainActor
@Test func row15IsNotMeasuredWithoutTheDisplayScale() async throws {
    let run = try await captured(scale: nil)
    #expect(run.results == [true, true, nil])
}

@MainActor
@Test func aLayerFailureLeavesTheLatencyUnmeasured() async throws {
    let run = try await captured { _, stream in
        stream.layerFailures = LayerFailures(count: 2, first: "renderer error -1")
    }
    #expect(run.results == [true, nil, true])
    #expect(run.note("14K") == "not measured: the display layer failed 2 times, first: renderer error -1")
}

@MainActor
@Test(arguments: [(KeptFrame.first, "run-1-last.png"), (.last, "run-1-first.png")])
func aFrameThatWasSavedIsNamedWhenTheOtherFails(failing: KeptFrame, written: String) async throws {
    let run = try await captured { _, stream in stream.failingSaves = [failing] }
    #expect(run.stream.saved.map(\.lastPathComponent) == [written])
    #expect(run.said.contains("Saved \(written) in runs/."))
    #expect(run.said.contains { $0.hasPrefix("Delete the .png files in runs/") })
    #expect(run.note("15K") == "1 of 2 frames saved")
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
                scale: 1, framesIn: framesDirectory)
        }
    }
    #expect(world.count("front") == 0)
    #expect(world.count("close") == 1)
    #expect(sink.records.filter { $0.note.hasPrefix("not measured") }.map(\.row) == ["13K", "14K", "15K"])
}
