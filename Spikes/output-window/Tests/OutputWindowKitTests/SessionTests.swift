import CoreGraphics
import Foundation
import Testing

@testable import OutputWindowKit

// MARK: The time limit

@Test(arguments: [Int.min, -1, 0, 1, 4, 301, 3600, Int.max])
func aTimeLimitOutsideTheRangeDoesNotExist(seconds: Int) {
    #expect(TimeLimit(seconds: seconds) == nil)
    #expect(throws: UsageError.self) {
        try parseArguments(["pin", "--step", "still", "--display", "D1", "--seconds", String(seconds)])
    }
}

@MainActor
@Test(arguments: [5, 60, 300])
func theTimeLimitClosesTheWindow(seconds: Int) async throws {
    let world = World()
    let sink = FakeSink()
    let session = try world.session(seconds: seconds, sink: sink)
    try session.prepareWindow(level: 1000)
    session.orderIn()
    while await session.pause() {}
    #expect(abs(world.time - Double(seconds)) < 0.11)
    #expect(world.count("close") == 1)
    #expect(world.window?.isOnScreen == false)
    #expect(sink.records.compactMap(\.fired) == [.time])
    #expect(world.count("_exit") == 0)
}

@MainActor
@Test func theTimeOfDayCannotExtendTheLimitAndSleepCountsTowardsIt() throws {
    let back = World()
    let first = try back.session()
    try first.prepareWindow(level: 1000)
    first.orderIn()
    back.wallOffset = -3600
    back.advance(61)
    #expect(back.count("close") == 1)

    let asleep = World()
    let other = try asleep.session()
    try other.prepareWindow(level: 1000)
    other.orderIn()
    asleep.wallOffset = 3600
    asleep.advance(0.1)
    #expect(asleep.count("close") == 1)
}

@MainActor
@Test func theLimitRunsBeforeTheWindowIsFirstShown() throws {
    let world = World()
    let session = try world.session(seconds: 5)
    try session.prepareWindow(level: 1000)
    world.advance(5.1)
    #expect(world.count("close") == 1)
    session.orderIn()
    #expect(world.count("front") == 0)
}

@MainActor
@Test func showingAgainDoesNotRestartTheLimit() async throws {
    let world = World()
    let session = try world.session(seconds: 5)
    try session.prepareWindow(level: 1000)
    session.orderIn()
    for time in 1...7 {
        world.at(Double(time)) {
            session.orderOut()
            session.orderIn()
        }
    }
    while await session.pause() {}
    #expect(abs(world.time - 5) < 0.11)
    #expect(world.count("front") >= 5)
    #expect(world.count("close") == 1)
}

// MARK: The other exits

struct ExitCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let use: @Sendable (World) -> Void
    /// Nil: closes, but is not one of the six exits.
    let fired: Exit?
}

private let exitCases = [
    ExitCase(testDescription: "key", use: { $0.hotKey?() }, fired: .key),
    ExitCase(testDescription: "double-click", use: { $0.doubleClick?() }, fired: .mouse),
    ExitCase(testDescription: "SIGINT", use: { $0.signal?(SIGINT) }, fired: .controlC),
    ExitCase(testDescription: "SIGHUP", use: { $0.signal?(SIGHUP) }, fired: .hangup),
    ExitCase(testDescription: "SIGTERM", use: { $0.signal?(SIGTERM) }, fired: nil),
]

@MainActor
@Test(arguments: exitCases)
func eachExitClosesTheWindowOnce(_ test: ExitCase) async throws {
    let world = World()
    let sink = FakeSink()
    let session = try world.session(sink: sink)
    try session.prepareWindow(level: 1000)
    session.orderIn()
    #expect(world.window?.isOnScreen == true)

    test.use(world)
    #expect(world.window?.isOnScreen == false)
    for other in exitCases { other.use(world) }
    session.finish()
    #expect(world.count("close") == 1)
    #expect(sink.records.compactMap(\.fired) == (test.fired.map { [$0] } ?? []))
    #expect(await session.pause() == false)

    // Nothing brings it back.
    session.orderIn()
    session.displaysChanged(.callback)
    #expect(world.count("front") == 1)
    #expect(world.window?.isOnScreen == false)
}

@MainActor
@Test func anExitBeforeTheWindowIsMadeKeepsItFromAppearing() throws {
    let world = World()
    let session = try world.session()
    world.hotKey?()
    try session.prepareWindow(level: 1000)
    session.orderIn()
    #expect(world.window == nil)
    #expect(world.count("front") == 0)
}

@MainActor
@Test func theExitsAreArmedBeforeTheWindowIsMade() throws {
    let world = World()
    let session = try world.session()
    #expect(world.events == ["signals", "timer", "hot key"])
    try session.prepareWindow(level: 1000)
    #expect(world.count("front") == 0)
    session.orderIn()
    #expect(world.events == ["signals", "timer", "hot key", "made", "frame", "front"])
}

@MainActor
@Test func withoutTheHotKeyNothingIsShown() throws {
    let world = World()
    world.hotKeyWorks = false
    let sink = FakeSink()
    #expect(throws: HotKeyUnavailable.self) { try world.session(sink: sink) }
    #expect(world.window == nil)
    #expect(world.count("front") == 0)
    #expect(sink.records.last?.note == "not measured: the hot key could not be registered")
}

@MainActor
@Test func thereIsOnlyOneWindow() throws {
    let world = World()
    let session = try world.session()
    try session.prepareWindow(level: 1000)
    session.orderIn()
    try session.prepareWindow(level: 25)
    #expect(world.count("made") == 1)
    #expect(world.window?.level == 1000)
}

@Test func everySignalHasARule() {
    #expect(SignalRules.endAtOnce == [SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE])
    #expect(SignalRules.ignored == [SIGTSTP, SIGTTIN, SIGTTOU])
    #expect(SignalRules.handled == [SIGINT, SIGTERM, SIGHUP])
    #expect(SignalRules.handled.allSatisfy { CloseCause(signal: $0) != nil })
}

// MARK: The watchdog

@MainActor
@Test(arguments: exitCases)
func aBlockedMainThreadIsForcedOutASecondAfterTheRequest(_ test: ExitCase) throws {
    let world = World()
    let sink = FakeSink()
    let session = try world.session(sink: sink)
    try session.prepareWindow(level: 1000)
    session.orderIn()
    world.mainIsBlocked = true
    test.use(world)
    world.advance(0.9)
    #expect(world.count("_exit") == 0)
    world.advance(0.2)
    #expect(world.count("_exit") == 1)
    #expect(world.count("close") == 0)
    #expect(sink.records.compactMap(\.fired) == [.stuck])
    world.advance(5)
    #expect(world.count("_exit") == 1)
}

@MainActor
@Test func aBlockedMainThreadIsForcedOutTwoSecondsAfterTheTimeLimit() throws {
    let world = World()
    let sink = FakeSink()
    let session = try world.session(seconds: 5, sink: sink)
    try session.prepareWindow(level: 1000)
    session.orderIn()
    world.mainIsBlocked = true
    for _ in 0..<69 { world.advance(0.1) }
    #expect(world.count("_exit") == 0)
    for _ in 0..<3 { world.advance(0.1) }
    #expect(world.count("_exit") == 1)
    #expect(sink.records.compactMap(\.fired) == [.stuck])
}

@MainActor
@Test func aLogThatHangsDoesNotStopTheForcedExit() throws {
    let world = World()
    let never = DispatchSemaphore(value: 0)
    let exits = ExitGuard(
        limit: .standard, clock: world, sources: world, logStuck: { never.wait() })
    try exits.arm {}
    world.mainIsBlocked = true
    exits.request(.exit(.key))
    world.advance(1.1)
    #expect(world.count("_exit") == 1)
    never.signal()
}

@MainActor
@Test func aProcessThatHangsAfterClosingIsForcedOutToo() throws {
    let world = World()
    let session = try world.session()
    session.finish()
    world.advance(1.1)
    #expect(world.count("_exit") == 1)
}

// MARK: Refusals

struct RefusalCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let change: @Sendable @MainActor (World) -> Void
    let refusal: Refusal
}

private let mirroredTarget = Display(id: 1, uuid: "uuid-A", bounds: target.bounds, mirrored: true)

private let refusals = [
    RefusalCase(testDescription: "unknown", change: { $0.connected = [second] }, refusal: .unknownDisplay),
    RefusalCase(testDescription: "only display", change: { $0.connected = [target] }, refusal: .onlyDisplay),
    RefusalCase(testDescription: "mirrored", change: { $0.connected = [mirroredTarget, second] }, refusal: .mirrored),
    RefusalCase(
        testDescription: "Terminal on the target",
        change: { $0.others = [Window(id: 1, pid: terminalPID, layer: 0, bounds: target.bounds, alpha: 1)] },
        refusal: .terminalOnTarget),
    RefusalCase(testDescription: "no Terminal", change: { $0.others = [] }, refusal: .terminalNotFound),
]

@MainActor
@Test(arguments: refusals)
func aRefusedCommandTouchesNothing(_ test: RefusalCase) {
    for purpose in [OutputSession.Purpose.safety, .measuring(.accessory, records: provenExits)] {
        let world = World()
        test.change(world)
        let sink = FakeSink()
        #expect(throws: SessionRefusal.unsafe(test.refusal)) { try world.session(purpose: purpose, sink: sink) }
        #expect(world.events.isEmpty)
        #expect(sink.records.isEmpty)
    }
}

@MainActor
@Test(arguments: refusals)
func theRefusalsAreCheckedAgainWhenTheWindowIsMade(_ test: RefusalCase) throws {
    let world = World()
    let session = try world.session()
    test.change(world)
    #expect(throws: SessionRefusal.unsafe(test.refusal)) { try session.prepareWindow(level: 1000) }
    session.orderIn()
    #expect(world.window == nil)
}

// MARK: Row 0 before anything else [C3]

private func without(_ name: String) -> [Record] { provenExits.filter { $0.condition.name != name } }

@MainActor
@Test(arguments: exitConditions)
func measuringNeedsEveryExitProven(name: String) throws {
    let needsRegularOnly = name.hasPrefix("regular/")
    for policy in Policy.allCases {
        let world = World()
        let purpose = OutputSession.Purpose.measuring(policy, records: without(name))
        if needsRegularOnly, policy == .accessory {
            _ = try world.session(purpose: purpose)
        } else {
            #expect(throws: SessionRefusal.exitsNotProven([name])) { try world.session(purpose: purpose) }
            #expect(world.events.isEmpty)
        }
    }
}

@Test func whatCountsAsProven() {
    let name = "accessory/key"
    func missing(_ records: [Record]) -> Bool {
        unprovenExits(policy: .accessory, records: without(name) + records) == [name]
    }
    func tool(_ passed: Bool?) -> Record { Record(row: "0", run: "a", condition: Condition(name: name), tool: passed) }
    func owner(_ yes: Bool, _ note: String = "") -> Record {
        Record(row: "0", run: "a", condition: Condition(name: name), owner: yes, note: note)
    }
    #expect(missing([]))
    #expect(missing([tool(true)]))
    #expect(missing([tool(false), owner(true)]))
    #expect(missing([tool(nil), owner(true)]))
    #expect(missing([tool(true), owner(false)]))
    #expect(!missing([tool(true), owner(true)]))
    #expect(!missing([tool(true), owner(true, "a bit slow")]))
    #expect(unprovenExits(policy: .accessory, records: []).count == 6)
    #expect(unprovenExits(policy: .regular, records: []).count == 8)
}

@MainActor
@Test func safetyNeedsNoProof() throws {
    let world = World()
    _ = try world.session(purpose: .safety)
    #expect(world.hotKey != nil)
}

// MARK: The proof of an exit

@MainActor
private func safetyRun(_ expected: Exit, _ use: @escaping @MainActor (World) -> Void) async throws -> [Record] {
    let world = World()
    let sink = FakeSink()
    let session = try world.session(
        seconds: 5, purpose: .safety, rows: ["0"], condition: "accessory/\(expected.rawValue)", sink: sink)
    world.at(2) { use(world) }
    var atExit: [Record]?
    world.onExit = { atExit = sink.records }
    try await measure(session) { session in
        try await safety(session, expected: expected, level: 1000) {
            world.mainIsBlocked = true
            for _ in 0..<80 { world.advance(0.1) }
        }
    }
    return atExit ?? sink.records
}

@MainActor
@Test func anExitIsProvenFromTheLog() async throws {
    func result(_ records: [Record], listed: Bool = false) -> Bool? {
        exitResult(run: "run-1", records: records, windowListed: { $0 == 9 && listed })?.tool
    }
    let key = try await safetyRun(.key) { $0.hotKey?() }
    #expect(result(key) == true)
    #expect(result(key, listed: true) == false)
    #expect(result(try await safetyRun(.mouse) { $0.doubleClick?() }) == true)
    #expect(result(try await safetyRun(.controlC) { $0.signal?(SIGINT) }) == true)
    #expect(result(try await safetyRun(.hangup) { $0.signal?(SIGHUP) }) == true)
    #expect(result(try await safetyRun(.time) { _ in }) == true)
    #expect(result(try await safetyRun(.stuck) { _ in }) == true)

    // The key does nothing and the time limit closes the window.
    #expect(result(try await safetyRun(.key) { _ in }) == false)
    #expect(result(try await safetyRun(.controlC) { $0.signal?(SIGTERM) }) == false)

    let proof = try #require(exitResult(run: "run-1", records: key, windowListed: { _ in false }))
    #expect(proof.condition == Condition(name: "accessory/key"))
    #expect(exitResult(run: "run-1", records: key + [proof], windowListed: { _ in false }) == nil)
    let noWindow = key.filter { $0.numbers.isEmpty }
    #expect(exitResult(run: "run-1", records: noWindow, windowListed: { _ in false }) == nil)
}

@Test func anAnswerToARunWithoutAResultIsRecognised() {
    let records = [
        Record(row: "1", run: "a", condition: Condition(name: "x"), tool: false),
        Record(row: "1", run: "b", condition: Condition(name: "x")),
    ]
    #expect(hasResult(row: "1", run: "a", records: records))
    #expect(!hasResult(row: "1", run: "b", records: records))
    #expect(!hasResult(row: "2", run: "a", records: records))
}

// MARK: Displays

@MainActor
@Test(arguments: [DisplaySignal.callback, .notification, .wake, .sampling])
func aRemovedDisplayHidesTheWindowFirstAndItsReturnSetsTheFrameFirst(signal: DisplaySignal) throws {
    let world = World()
    let sink = FakeSink()
    let session = try world.session(sink: sink)
    try session.prepareWindow(level: 1000)
    session.orderIn()

    world.events = []
    let logged = sink.records.count
    world.connected = [second]
    session.displaysChanged(signal)
    #expect(world.events == ["out"])
    #expect(sink.records.count == logged + 1)
    session.displaysChanged(signal)
    #expect(world.window?.isOnScreen == false)
    #expect(sink.records.count == logged + 1)

    world.events = []
    let returned = Display(id: 7, uuid: "uuid-A", bounds: target.bounds.offsetBy(dx: -4000, dy: 0), mirrored: false)
    world.connected = [second, returned]
    session.displaysChanged(signal)
    #expect(world.events == ["frame", "front"])
    #expect(world.window?.frame == returned.bounds)
    #expect(sink.records.count == logged + 2)
}

@MainActor
@Test func aHiddenPlacementKeepsTheWindowOffTheScreen() throws {
    let world = World()
    let session = try world.session()
    try session.prepareWindow(level: 1000)
    world.connected = [second]
    session.displaysChanged(.callback)
    session.orderIn()
    #expect(world.count("front") == 0)

    world.connected = [target, second]
    session.displaysChanged(.callback)
    #expect(world.count("front") == 1)
}

@MainActor
@Test(arguments: [DisplaySignal.callback, .notification, .wake, .sampling])
func aReturnedDisplayWithTerminalOnItStaysFree(signal: DisplaySignal) throws {
    let world = World()
    let sink = FakeSink()
    let session = try world.session(sink: sink)
    try session.prepareWindow(level: 1000)
    session.orderIn()

    // Lid closed: Terminal moves to the target. Lid open: it is still there.
    world.connected = [target]
    session.displaysChanged(signal)
    world.others = [Window(id: 1, pid: terminalPID, layer: 0, bounds: target.bounds, alpha: 1)]
    world.connected = [target, second]
    session.displaysChanged(signal)
    let logged = sink.records.count
    session.displaysChanged(signal)
    #expect(world.window?.isOnScreen == false)
    #expect(world.count("front") == 1)
    #expect(sink.records.last?.note.contains("terminalOnTarget") == true)
    #expect(sink.records.count == logged)

    world.others = [terminalAway]
    session.displaysChanged(signal)
    #expect(world.window?.isOnScreen == true)
    #expect(world.count("front") == 2)
}

@MainActor
@Test func aSignalDoesNotShowAWindowTheCommandHasHidden() throws {
    let world = World()
    let session = try world.session()
    try session.prepareWindow(level: 1000)
    session.orderIn()
    session.orderOut()
    session.displaysChanged(.callback)
    #expect(world.window?.isOnScreen == false)
}

@MainActor
@Test func samplingDoesNotPushTheWindowToTheFront() async throws {
    let world = World()
    let session = try world.session()
    try session.prepareWindow(level: 1000)
    session.orderIn()
    for _ in 0..<20 { _ = await session.pause() }
    #expect(world.count("front") == 1)
}

@Test func appKitCountsFromTheBottomOfTheMainDisplay() {
    let above = CGRect(x: 100, y: -1080, width: 1920, height: 1080)
    #expect(appKitFrame(target.bounds, mainDisplayHeight: 1440) == target.bounds)
    #expect(appKitFrame(above, mainDisplayHeight: 1440) == CGRect(x: 100, y: 1440, width: 1920, height: 1080))
    #expect(appKitFrame(second.bounds, mainDisplayHeight: 1440).minY == 360)
}
