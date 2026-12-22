import Foundation
import Testing

@testable import ClickerKit

private let downCode = 0x79
private let leftShift: UInt32 = 0xE1

// MARK: The rule

@Test func onlyAnEventWithAReportOfTheClickerIsSwallowed() {
    var matcher = TapMatcher(learned: mapping.keys)
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [], at: 10) == .wait)
    matcher.hid(pageDown, .down, at: 10)
    // Another learned key, another key, the other edge.
    #expect(matcher.event(keyCode: 0x74, .down, modifiers: [], at: 10) == .wait)
    #expect(matcher.event(keyCode: 0x00, .down, modifiers: [], at: 10) == .pass)
    #expect(matcher.event(keyCode: downCode, .up, modifiers: [], at: 10) == .wait)
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [], at: 10) == .swallow)
    // Used up.
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [], at: 10) == .wait)
}

@Test(arguments: [(-0.051, false), (-0.049, true), (0, true), (0.049, true), (0.051, false)])
func theReportHasToBeWithinFiftyMilliseconds(offset: Double, isSwallowed: Bool) {
    var matcher = TapMatcher(learned: mapping.keys)
    matcher.hid(pageDown, .down, at: 10)
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [], at: 10 + offset) == (isSwallowed ? .swallow : .wait))
}

@Test func aChordThatWasNotLearnedSwallowsNothing() {
    var matcher = TapMatcher(learned: mapping.keys)
    matcher.hid(Chord(usage: pageDown.usage, modifiers: [leftShift]), .down, at: 10)
    matcher.hid(f5Key, .down, at: 10)
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [leftShift], at: 10) == .wait)
    #expect(matcher.event(keyCode: 0x60, .down, modifiers: [], at: 10) == .pass)
}

/// The key of the keyboard goes through whichever of the two events comes first.
@Test(arguments: [0, -0.03, 0.03], [true, false])
func ofTheSameKeyOnBothOnlyOneIsSwallowed(offset: Double, clickerReportsFirst: Bool) {
    var matcher = TapMatcher(learned: mapping.keys)
    for edge in [Edge.down, .up] {
        let time = edge == .down ? 10.0 : 10.2
        if clickerReportsFirst { matcher.hid(pageDown, edge, at: time) }
        matcher.keyboard(pageDown, edge, at: time + offset)
        if !clickerReportsFirst { matcher.hid(pageDown, edge, at: time) }
        // The event at the time of the keyboard's report is the one that passes.
        #expect(matcher.event(keyCode: downCode, edge, modifiers: [], at: time + offset) == .pass)
        #expect(matcher.event(keyCode: downCode, edge, modifiers: [], at: time) == .swallow)
    }
}

@Test func aLateReportOfTheClickerDoesNotTakeAKeyOfTheKeyboard() {
    var matcher = TapMatcher(learned: mapping.keys)
    // The clicker's event has gone through; then its report comes, then the keyboard's event.
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [], at: 10) == .wait)
    matcher.letThrough(keyCode: downCode, .down, at: 10)
    matcher.hid(pageDown, .down, at: 10)
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [], at: 10.03) == .wait)
}

@Test func anExtraModifierPasses() {
    let shifted = Chord(usage: pageUp.usage, modifiers: [leftShift])
    var matcher = TapMatcher(learned: [pageDown, shifted])
    matcher.hid(pageDown, .down, at: 10)
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [0xE3], at: 10) == .pass)
    matcher.hid(shifted, .down, at: 10)
    #expect(matcher.event(keyCode: 0x74, .down, modifiers: [leftShift], at: 10) == .swallow)
}

/// An app that saw a key go down must see it come up.
@Test func anUpFollowsItsDown() {
    var matcher = TapMatcher(learned: mapping.keys)
    func press(downGoesThrough: Bool, at time: Double) -> [TapDecision] {
        if downGoesThrough { matcher.letThrough(keyCode: downCode, .down, at: time) }
        matcher.hid(pageDown, .down, at: time)
        let down = downGoesThrough ? .pass : matcher.event(keyCode: downCode, .down, modifiers: [], at: time)
        matcher.hid(pageDown, .up, at: time + 0.1)
        return [down, matcher.event(keyCode: downCode, .up, modifiers: [], at: time + 0.1)]
    }
    #expect(press(downGoesThrough: false, at: 10) == [.swallow, .swallow])
    #expect(press(downGoesThrough: true, at: 11) == [.pass, .pass])
    #expect(press(downGoesThrough: false, at: 12) == [.swallow, .swallow])
    // The down is swallowed and its up missed: that must not swallow the up of the next press.
    matcher.hid(pageDown, .down, at: 13)
    #expect(matcher.event(keyCode: downCode, .down, modifiers: [], at: 13) == .swallow)
    matcher.letThrough(keyCode: downCode, .up, at: 13.1)
    #expect(press(downGoesThrough: true, at: 14) == [.pass, .pass])
}

@Test func theKeyCodesOfTheSpec() {
    let codes: [UInt32: Int] = [
        0x4B: 0x74, 0x4E: 0x79, 0x50: 0x7B, 0x4F: 0x7C, 0x51: 0x7D, 0x52: 0x7E, 0x05: 0x0B, 0x37: 0x2F, 0x3E: 0x60,
        0x29: 0x35, 0x2B: 0x30, 0x2C: 0x31, 0x28: 0x24,
    ]
    for id in UInt32(0)...0xFF { #expect(keyCode(of: key(id)) == codes[id]) }
    #expect(keyCode(of: consumer(0x4E)) == nil)
}

@Test(arguments: [
    // Arrows carry the number pad and Fn flags, and Caps Lock is no modifier here.
    (0xA1_0100, []), (0x2_0002, [0xE1]), (0x2_0004, [0xE5]), (0x2_0006, [0xE1, 0xE5]), (0x2_0000, [0xE1]),
    (0x4_0001, [0xE0]), (0x4_2000, [0xE4]), (0x8_0020, [0xE2]), (0x8_0040, [0xE6]), (0x10_0008, [0xE3]),
    (0x10_0010, [0xE7]), (0x1E_0000, [0xE0, 0xE1, 0xE2, 0xE3]),
] as [(UInt64, Set<UInt32>)])
func theFlagsNameTheModifiers(flags: UInt64, usages: Set<UInt32>) {
    #expect(modifierUsages(flags: flags) == usages)
}

@Test func theUnitOfATimestampIsTheOneThatMakesItRecent() {
    // 100,000 s after the start, 125/3 ns per tick; the event is 10 ms old.
    let now: UInt64 = 2_400_000_000_000
    let seconds = { (timestamp: UInt64) in eventSeconds(timestamp, nowTicks: now, numer: 125, denom: 3) }
    #expect(seconds(now - 240_000).map { abs($0 - 99_999.99) < 1e-6 } == true)
    #expect(seconds(99_999_990_000_000).map { abs($0 - 99_999.99) < 1e-6 } == true)
    #expect(seconds(0) == nil && seconds(now / 2) == nil && seconds(.max) == nil)
}

// MARK: The callback

/// Unchecked: used on one thread.
private final class Pauses: @unchecked Sendable {
    var time = 10.0
    var asked: [Double] = []
    var during: (Double) -> Void = { _ in }
}

private func swallowing() throws -> TapRequest {
    .swallowing(
        try SwallowPermit.granted(
            profile: profile(), all: [laptop, clicker], proof: laptopKey, confirmed: .pressed(by: 1)))
}

private func watching(_ request: TapRequest, _ pauses: Pauses = Pauses()) -> TapWatcher {
    TapWatcher(
        request, learned: mapping.keys, uptime: { pauses.time },
        pause: {
            pauses.asked.append($0)
            pauses.during($0)
        })
}

private func pageDownEvent(_ edge: Edge = .down, isRepeat: Bool = false, at time: Double? = 10) -> TapEvent {
    TapEvent(keyCode: downCode, edge: edge, isRepeat: isRepeat, modifiers: [], at: time)
}

@Test func aListeningTapNeverDiscards() throws {
    #expect(tapOption(.listening, listening: 1, discarding: 0) == 1)
    #expect(tapOption(try swallowing(), listening: 1, discarding: 0) == 0)

    let pauses = Pauses()
    let watcher = watching(.listening, pauses)
    for edge in [Edge.down, .up] {
        watcher.clicker(pageDown, edge, at: 10)
        #expect(watcher.passes(pageDownEvent(edge)))
    }
    #expect(watcher.passes(pageDownEvent()))
    #expect(pauses.asked.isEmpty)
    #expect(watcher.counts.learnedDowns == 2 && watcher.counts.swallowed == 0)
    // The same reports and events do make a swallowing tap discard.
    let other = watching(try swallowing())
    other.clicker(pageDown, .down, at: 10)
    #expect(!other.passes(pageDownEvent()))
}

@Test(arguments: [(0.010, false), (0.025, true)])
func aLateReportIsWaitedForTwentyMilliseconds(delay: Double, passes: Bool) throws {
    let pauses = Pauses()
    let watcher = watching(try swallowing(), pauses)
    pauses.during = { seconds in
        #expect(seconds <= TapWatcher.patience)
        let arrives = 10 + delay
        if pauses.time < arrives, arrives <= pauses.time + seconds {
            pauses.time = arrives
            watcher.clicker(pageDown, .down, at: 10)
        } else {
            pauses.time += seconds
        }
    }
    #expect(watcher.passes(pageDownEvent()) == passes)
    #expect(pauses.time <= 10 + TapWatcher.patience + 1e-9)
}

@Test func aKeyOfTheLaptopAlonePasses() throws {
    let pauses = Pauses()
    pauses.during = { pauses.time += $0 }
    let watcher = watching(try swallowing(), pauses)
    // With its report there is nothing to wait for; without, only a learned key waits.
    watcher.keyboard(pageDown, .down, at: 10)
    #expect(watcher.passes(pageDownEvent()))
    #expect(watcher.passes(TapEvent(keyCode: 0, edge: .down, isRepeat: false, modifiers: [], at: 10)))
    #expect(pauses.asked.isEmpty)
    #expect(watcher.passes(pageDownEvent()))
    #expect(!pauses.asked.isEmpty)
    #expect(watcher.counts.swallowed == 0 && watcher.counts.letThrough == 2 && watcher.counts.allDowns == 3)
}

@Test func whatCannotBeMatchedPasses() throws {
    let watcher = watching(try swallowing())
    watcher.clicker(pageDown, .down, at: 10)
    // A repeat and an event of unknown time do not use the report up.
    #expect(watcher.passes(pageDownEvent(isRepeat: true)))
    #expect(watcher.passes(pageDownEvent(at: nil)))
    #expect(!watcher.passes(pageDownEvent()))
    // The apps have seen it repeat, so they get the up as well.
    #expect(watcher.passes(pageDownEvent(isRepeat: true, at: 10.5)))
    watcher.clicker(pageDown, .up, at: 11)
    #expect(watcher.passes(pageDownEvent(.up, at: 11)))
}

@Test func afterTheStopEverythingPassesAndNothingWaits() throws {
    let pauses = Pauses()
    let watcher = watching(try swallowing(), pauses)
    pauses.during = { _ in
        // The tap is removed while the callback waits, then the report comes.
        watcher.stop()
        watcher.clicker(pageDown, .down, at: 10)
    }
    #expect(watcher.passes(pageDownEvent()))
    #expect(pauses.asked.count == 1)
    let counts = watcher.counts
    #expect(watcher.passes(pageDownEvent()))
    #expect(watcher.counts == counts && counts.swallowed == 0)
}

/// With the real clock and semaphore, and without a report.
@Test func theRealWaitEnds() throws {
    let watcher = TapWatcher(try swallowing(), learned: mapping.keys)
    let start = ContinuousClock.now
    #expect(watcher.passes(pageDownEvent()))
    #expect(ContinuousClock.now - start < .milliseconds(500))
}

// MARK: Before a tap is created

@Test func aTapNeedsWhatASeizeNeeds() throws {
    let short = tapping(swallow: true)
    #expect(throws: Stop.self) { try cleared(short, records: []) }
    #expect(throws: Never.self) { try cleared(short, records: provenExits()) }
    #expect(throws: Stop.self) { try cleared(tapping(swallow: true, seconds: 11), records: provenExits()) }
    let proven = provenExits() + Exit.underTap.flatMap { exitRun("tap/\($0.rawValue)") }
    #expect(throws: Never.self) { try cleared(tapping(swallow: true, seconds: 300), records: proven) }
    #expect(throws: Stop.self) { try cleared(tapping(swallow: true, exit: .time, seconds: 11), records: proven) }
    // A tap that swallows nothing cannot prove the exits of one that does.
    #expect(throws: Stop.self) { try cleared(tapping(swallow: false, exit: .time), records: proven) }
    #expect(throws: Stop(code: 2, message: "refused: only seize may run under sudo")) {
        try cleared(short, asRoot: true)
    }
    // Listening needs no exits.
    #expect(throws: Never.self) { try cleared(tapping(swallow: false, seconds: 60), records: []) }
}

@Test func withoutAccessibilityNothingIsSwallowed() throws {
    #expect(throws: Never.self) { try cleared(tapping(swallow: false), accessibility: false) }
    for permission in [true, false] {
        let stop = #expect(throws: Stop.self) {
            try cleared(tapping(swallow: true), permission: permission, accessibility: false)
        }
        #expect(stop?.code == 3)
        #expect(stop?.message.hasPrefix(permission ? "Accessibility" : "Input Monitoring") == true)
    }
}

// MARK: The tap of a run

private func tapped(_ command: Command, _ world: World = World(), profile stored: Profile = profile()) throws -> World {
    world.hasTap = true
    let proven = provenExits(seized: "user") + Exit.underTap.flatMap { exitRun("tap/\($0.rawValue)") }
    world.start(try cleared(command, profile: stored, records: proven))
    world.prove()
    return world
}

@Test func onlySwallowMakesATapThatCanDiscard() throws {
    for (command, event) in [
        (tapping(swallow: false), ["tap listening"]), (tapping(swallow: true), ["tap discarding"]),
        (seizing, ["tap listening"]), (listening, ["tap listening"]),
        // No witness where row 4 is not asked for.
        (proving(.time), []), (provingSeized(.time), []), (learning, []),
    ] {
        let world = try tapped(command)
        #expect(world.events.filter { $0.hasPrefix("tap") } == event)
        #expect(world.beats.keys.contains(.tap) == !event.isEmpty)
    }
}

@Test func theTapComesAfterTheStartRecordAndTheOpen() throws {
    let world = World()
    world.hasTap = true
    world.start(try cleared(tapping(swallow: true, exit: .time)))
    world.typeGo()
    world.send(pageDown.usage, 1, from: 1)
    #expect(world.tapRequests.isEmpty)
    let mark = world.events.count
    world.send(pageDown.usage, 0, from: 1)
    #expect(world.events[mark...] == ["close 1", "record 0", "open 1", "tap discarding", "record 0"])
    #expect(world.exclusiveOpens.isEmpty)
    #expect(world.records("0").map(\.numbers) == [[Record.startedKey: 1], [Record.seenAtStartKey: 1]])
    #expect(world.records("0").allSatisfy { $0.condition.name == "C1/USB/tap/time/none" })
}

@Test func aStartThatCannotBeLoggedCreatesNoTap() throws {
    let world = World()
    world.logFails = { $0.numbers[Record.startedKey] == 1 }
    _ = try tapped(tapping(swallow: true, exit: .time), world)
    #expect(world.tapRequests.isEmpty && world.openNow.isEmpty)
    #expect(world.count("done 1") == 1)
}

@Test func aTapThatIsNotListedIsNotSeen() throws {
    let world = World()
    world.tapIsListed = false
    _ = try tapped(tapping(swallow: true, exit: .time), world)
    world.advance(10.2)
    #expect(exitRunState(world.records) == .notMeasured)
}

/// The guard sees the registry as it is after the press, as for a seize.
@Test(arguments: [
    ([laptop, interface(1, heldByOther: true)], Refusal.heldByOther), ([laptop, interface(1, builtIn: true)], .builtIn),
    ([laptop, clicker, interface(2, location: 2)], .ambiguous), ([laptop, clicker, interface(2)], .interfaceUnclear),
    ([laptop], .notConfirmed), ([clicker], .noKeyboardProof),
])
func theGuardIsAskedBeforeASwallowingTap(connected: [Interface], refusal: Refusal) throws {
    let world = World()
    world.hasTap = true
    world.start(try cleared(tapping(swallow: true)))
    world.typeGo()
    world.send(pageDown.usage, 1, from: 1)
    world.connected = connected
    world.send(pageDown.usage, 0, from: 1)
    #expect(world.tapRequests.isEmpty)
    #expect(world.openNow.isEmpty)
    #expect(world.count("done 2") == 1)
    #expect(world.records.isEmpty)
    #expect(throws: refusal) {
        try SwallowPermit.granted(
            profile: profile(), all: connected, proof: laptopKey, confirmed: .pressed(by: 1))
    }
}

@Test func aSwallowingTapNeedsAPhysicalKeyboard() throws {
    for (swallow, tap) in [(true, []), (false, [TapRequest.listening])] {
        let world = World()
        world.hasTap = true
        world.connected = [laptop, interface(200, vendor: 5, product: 6, transport: "Virtual"), clicker]
        world.start(try cleared(tapping(swallow: swallow)))
        world.typeGo(on: 200)
        // Refused at the proof already.
        #expect(world.openNow.isEmpty == swallow)
        world.press(pageDown.usage, from: 1)
        #expect(world.tapRequests == tap)
    }
}

// MARK: The end of a tap

private enum TapEnd: CaseIterable {
    case time, interrupt, terminate, hangup, keyboardLost, clickerGone, disabled
}

/// Removed once, whatever the cause, before any device is closed and after the exit is logged.
@Test(arguments: TapEnd.allCases, [tapping(swallow: true, exit: .time), tapping(swallow: true), seizing])
private func theTapIsRemovedOnEveryWayOut(end: TapEnd, command: Command) throws {
    let world = try tapped(command)
    #expect(world.tapRequests.count == 1)
    let mark = world.events.count
    switch end {
    case .time: world.advance(60.2)
    case .interrupt: world.signal?(SIGINT)
    case .terminate: world.signal?(SIGTERM)
    case .hangup: world.signal?(SIGHUP)
    case .keyboardLost: world.connect([clicker])
    case .clickerGone:
        world.connect([laptop])
        // A seize waits for its clicker, and a listening tap takes nothing.
        if command == seizing { return #expect(world.count("tap off") == 0) }
    case .disabled: world.disabled?("it was too slow")
    }
    let after = Array(world.events[mark...])
    let off = try #require(after.firstIndex(of: "tap off"))
    #expect(world.count("tap off") == 1)
    #expect(world.openNow.isEmpty)
    // What has gone is closed at once; everything else after the tap.
    let gone: Set = end == .keyboardLost ? ["close 100"] : end == .clickerGone ? ["close 1"] : []
    #expect(!after[..<off].contains { $0.hasPrefix("close") && !gone.contains($0) })
    if command == tapping(swallow: true, exit: .time) {
        #expect(try #require(after.firstIndex(of: "record 0")) < off)
    }
    // Nothing is taken from the keyboard any more, and no other tap follows.
    #expect(world.event(pageDown.usage, .down))
    world.connect([laptop, interface(7)])
    world.advance(1)
    #expect(world.tapRequests.count == 1 && world.count("tap off") == 1)
}

@Test(arguments: [true, false])
func aTapThatComesTooLateOrNotAtAllIsRemoved(fails: Bool) throws {
    let world = World()
    if fails { world.tapFails = true } else { world.whileCreating = { world.signal?(SIGINT) } }
    _ = try tapped(tapping(swallow: true), world)
    #expect(world.events.contains("tap off"))
    #expect(world.openNow.isEmpty)
    #expect(world.count("done 1") == 1)
}

@Test func aDisabledTapEndsTheRunAndFailsRowTen() throws {
    let world = try tapped(tapping(swallow: true))
    world.disabled?("it was too slow")
    #expect(world.records("10").map(\.tool) == [false])
    #expect(world.count("done 1") == 1)
    let exiting = try tapped(tapping(swallow: true, exit: .time))
    exiting.disabled?("it was too slow")
    #expect(exiting.records("10").isEmpty)
    #expect(exitRunState(exiting.records) == .notMeasured)
}

@Test func aRunWithoutATapDoesNotWatchItsThread() throws {
    let world = World()
    world.hasTap = true
    world.start(try cleared(provingSeized(.time)))
    world.prove()
    world.stuck = [.tap]
    world.advance(5)
    #expect(world.beats[.tap] == nil && world.count("_exit") == 0)
}

/// The witness only listens, but a stuck one ends the run as well.
@Test func aStuckWitnessEndsTheRun() throws {
    let world = try tapped(seizing)
    world.stuck = [.tap]
    world.advance(2.2)
    #expect(world.count("_exit") == 1)
}

// MARK: Row 10

@Test func theTotalsOfRowTen() throws {
    let world = try tapped(tapping(swallow: true))
    for _ in 0..<3 {
        #expect(world.pressWithEvents(pageDown.usage, from: 1) == [false, false])
        #expect(world.pressWithEvents(pageDown.usage, from: 100) == [true, true])
        #expect(world.pressWithEvents(pageUp.usage, from: 100) == [true, true])
        #expect(world.pressWithEvents(pageUp.usage, from: 1) == [false, false])
    }
    world.advance(10.2)
    let record = try #require(world.records("10").first)
    #expect(record.tool == true && record.condition.name == "C1/USB/tap/none")
    var numbers = record.numbers
    // The made-up ticks are whole milliseconds, the events are not.
    for key in [Record.medianGapMsKey, Record.maxGapMsKey] { #expect(numbers.removeValue(forKey: key)! < 1.001) }
    #expect(
        numbers == [
            Record.clickerDownsKey: 6, Record.swallowedKey: 6, Record.letThroughKey: 6, Record.repeatsKey: 0,
            Record.keyboardLearnedKey: 6,
        ])
    #expect(world.records.map(\.row) == ["7", "10"])
    #expect(world.said.last?.hasPrefix("clicker-spike note 10 ") == true)
}

struct RowTenCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var swallow = true
    var fromClicker = 0
    var fromKeyboard = 0
    /// Events of the clicker that no report came for in time.
    var leaked = 0
    var mapping = ClickerKitTests.mapping
    let result: Bool?
}

@Test(arguments: [
    RowTenCase(testDescription: "nothing pressed", result: nil),
    RowTenCase(testDescription: "nothing typed", fromClicker: 2, result: nil),
    RowTenCase(testDescription: "both", fromClicker: 2, fromKeyboard: 2, result: true),
    RowTenCase(testDescription: "one leaked", fromClicker: 2, fromKeyboard: 2, leaked: 1, result: false),
    RowTenCase(testDescription: "listen-only", swallow: false, fromClicker: 2, fromKeyboard: 2, result: nil),
    RowTenCase(
        testDescription: "a media key", fromClicker: 2, fromKeyboard: 2,
        mapping: [pageDown: .next, Chord(usage: consumer(0xB6)): .previous], result: false),
    RowTenCase(
        testDescription: "a key without a code", fromClicker: 2, fromKeyboard: 2,
        mapping: [pageDown: .next, Chord(usage: key(0x11)): .previous], result: nil),
])
func rowTen(_ test: RowTenCase) throws {
    let world = try tapped(tapping(swallow: test.swallow), profile: profile(mapping: test.mapping))
    for _ in 0..<test.fromClicker { world.pressWithEvents(pageDown.usage, from: 1) }
    for _ in 0..<test.fromKeyboard { world.pressWithEvents(pageDown.usage, from: 100) }
    for _ in 0..<test.leaked {
        world.advance(0.1)
        world.event(pageDown.usage, .down)
        world.press(pageDown.usage, from: 1)
    }
    world.advance(10.2)
    #expect(world.records("10").map(\.tool) == [test.result])
}

// MARK: The witness

@Test func theWitnessCountsWhatReachesTheOtherApps() throws {
    let world = try tapped(seizing)
    for _ in 0..<10 { world.press(pageDown.usage, from: 1) }
    #expect(world.watcher?.passes(TapEvent(keyCode: 0, edge: .down, isRepeat: false, modifiers: [], at: 0)) == true)
    world.advance(60.2)
    let quiet = try #require(world.records("4").first?.numbers)
    #expect(quiet[Record.witnessKey] == 0 && quiet[Record.witnessAllKey] == 1)

    let leaking = try tapped(seizing)
    for _ in 0..<10 { leaking.press(pageDown.usage, from: 1) }
    #expect(leaking.event(pageDown.usage, .down))
    leaking.advance(60.2)
    #expect(leaking.records("4").first?.numbers[Record.witnessKey] == 1)
    #expect(verdict(row: "4", condition: leaking.records("4")[0].condition, records: leaking.records) == .no)
}

/// Whatever the count: without it a learned key of the keyboard would pass for a press of the clicker.
@Test(arguments: [(seizing, "4"), (listening, "7")], [0, 2])
func whereAWitnessRanTheKeysOfTheKeyboardAreCounted(run: (command: Command, row: String), typed: Int) throws {
    let world = try tapped(run.command)
    for _ in 0..<10 { world.pressWithEvents(pageDown.usage, from: 1) }
    for _ in 0..<typed { world.pressWithEvents(pageDown.usage, from: 100) }
    world.advance(60.2)
    let numbers = try #require(world.records(run.row).first?.numbers)
    #expect(numbers[Record.keyboardLearnedKey] == Double(typed))
    #expect(numbers[Record.witnessAllKey] == Double(10 + typed))
    // A control run in which the keyboard sent the key as well shows nothing.
    #expect(numbers[Record.witnessKey] == (run.row == "7" && typed > 0 ? nil : Double(10 + typed)))
}

@Test func aControlRunMakesASilentWitnessCount() throws {
    let control = try tapped(listening)
    control.pressWithEvents(pageDown.usage, from: 1)
    control.advance(60.2)
    let world = try tapped(seizing, World(run: "20260101-130000-000-42-seize"))
    for _ in 0..<10 { world.press(pageDown.usage, from: 1) }
    _ = world.watcher?.passes(TapEvent(keyCode: 0, edge: .down, isRepeat: false, modifiers: [], at: 0))
    world.advance(60.2)
    let condition = world.records("4")[0].condition
    #expect(verdict(row: "4", condition: condition, records: world.records) == .notRun)
    #expect(verdict(row: "4", condition: condition, records: control.records + world.records) == .ask)
}

@Test(arguments: [true, false])
func withoutAWitnessTheRunGoesOn(isMediaClicker: Bool) throws {
    let world = World()
    world.tapFails = !isMediaClicker
    let media: [Chord: Action] = [pageDown: .next, Chord(usage: consumer(0xB6)): .previous]
    _ = try tapped(seizing, world, profile: isMediaClicker ? profile(mapping: media) : profile())
    #expect(world.openNow == [1, 100])
    for _ in 0..<10 { world.press(pageDown.usage, from: 1) }
    world.advance(60.2)
    let numbers = try #require(world.records("4").first?.numbers)
    #expect(numbers[Record.witnessKey] == nil && numbers[Record.witnessAllKey] == nil)
}

// MARK: The source

@Test func thereIsOnePlaceThatCreatesATap() throws {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources")
    let text = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        .map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    func count(_ part: String) -> Int { text.components(separatedBy: part).count - 1 }
    #expect(count("tapCreate") == 1)
    #expect(count("options: option(request)") == 1)
    #expect(count("defaultTap") == 1)
    #expect(count("tapOption(request, listening: .listenOnly, discarding: .defaultTap)") == 1)
    // Only `granted` makes a permit, from the guard's answer.
    #expect(count("SwallowPermit(") == 1)
    #expect(count("SwallowPermit(try mayCapture(") == 1)
    // Never enabled again, and no event is made or sent.
    #expect(count("tapEnable(") == 1 && count("enable: false") == 1)
    for part in ["CGEventTapCreate", "CGEventTapEnable", "CGRequest", "AXIsProcessTrusted", "tapPostEvent", ".post("] {
        #expect(count(part) == 0)
    }
}
