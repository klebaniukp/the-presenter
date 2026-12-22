import Foundation
import Testing

@testable import ClickerKit

private let consumerPart = consumerInterface()
private let twoParts = profile(senders: [clicker, consumerPart])

/// Up to the point where the clicker is seized, or refused.
private func seize(
    _ world: World = World(), _ command: Command = seizing, asRoot: Bool = false, profile stored: Profile = profile()
) throws -> World {
    world.start(try cleared(command, asRoot: asRoot, profile: stored))
    world.prove()
    return world
}

// MARK: Before anything is opened

@Test func aLockedRunIsRefusedWithExitCode2() throws {
    for records in [[], provenExits(), provenExits() + exitRun("shared/stuck", .noEnd, at: 99)] {
        let stop = #expect(throws: Stop.self) { try cleared(seizing, records: records) }
        #expect(stop?.code == 2)
        #expect(stop?.message.hasPrefix("refused: these exits are not proven") == true)
    }
    // Ten seconds need the shared lines only; as root the user's lines do not count.
    #expect(throws: Never.self) { try cleared(provingSeized(.time), records: provenExits()) }
    #expect(throws: Stop.self) { try cleared(seizing, asRoot: true, records: provenExits(seized: "user")) }
}

@Test func withoutPermissionNothingStarts() {
    for command in [seizing, listening, learning, proving(.time)] {
        #expect(throws: Stop(
            code: 3, message: "Input Monitoring is not allowed for this Terminal: clicker-spike access --ask")
        ) { try cleared(command, permission: false) }
    }
}

@Test func theOrdinaryRefusalsComeBeforeThePermissionIsLookedAt() {
    var asked = false
    _ = try? preflight(
        seizing, asRoot: false, profile: profile(), records: [], mappingSet: { nil },
        permission: {
            asked = true
            return true
        })
    #expect(!asked)
}

@Test func onlySeizeStartsAsRoot() {
    for command in [listening, learning, proving(.time)] {
        #expect(throws: Stop(code: 2, message: "refused: only seize may run under sudo")) {
            try cleared(command, asRoot: true)
        }
    }
    #expect(throws: Never.self) { try cleared(seizing, asRoot: true) }
}

@Test(arguments: [
    (false, false, true), (true, true, true), (false, true, false), (true, false, false), (false, nil, false),
    (true, nil, false),
])
func theMappingHasToAgreeWithTheFlag(flag: Bool, isSet: Bool?, starts: Bool) {
    let result = Result { try cleared(.listen(alias: "C1", mapped: flag, RunOptions()), mapping: isSet) }
    switch result {
    case .success: #expect(starts)
    case .failure(let error): #expect(!starts && (error as? Stop)?.code == 2)
    }
}

@Test func anUnlearnedClickerIsRefused() {
    #expect(throws: Stop(code: 2, message: "C1 is not learned: clicker-spike learn C1")) {
        try cleared(seizing, profile: nil)
    }
    #expect(throws: Stop.self) { try cleared(.listen(alias: "C2", mapped: false, RunOptions())) }
    #expect(throws: Stop.self) { try cleared(.seize(alias: "C1", exit: .time, RunOptions(seconds: 11))) }
    #expect(throws: Stop.self) { try cleared(.tap(alias: "C1", swallow: true, exit: nil, RunOptions())) }
}

// MARK: Opening

@Test func onlyTheClickerIsSeizedAndOnlyAfterItsKeyIsUp() throws {
    let world = World()
    world.connected = [laptop, clicker, consumerPart]
    world.start(try cleared(seizing))
    world.typeGo()
    world.send(pageDown.usage, 1, from: 1)
    #expect(world.exclusiveOpens.isEmpty)
    world.send(pageDown.usage, 0, from: 1)
    #expect(world.exclusiveOpens == [1])
    #expect(world.openOptionsOf == [1: 1, 100: 0])
    #expect(world.records("3").map(\.tool) == [true])
}

@Test func aSharedOpenNeverCarriesTheSeizeOption() throws {
    #expect(openOptions(.shared(1), seize: 1) == 0)
    for command in [listening, learning, proving(.time)] {
        let world = World()
        world.start(try cleared(command))
        world.prove()
        world.advance(1)
        world.connect([laptop])
        world.connect([laptop, interface(7)])
        #expect(!world.requests.isEmpty)
        #expect(world.requests.allSatisfy { $0.options == 0 })
    }
    let world = try seize()
    for (request, options) in world.requests {
        if case .shared = request { #expect(options == 0) } else { #expect(options == 1) }
    }
}

struct ChangeCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// Changes the registry after the press went down, before it is up.
    let connected: [Interface]
    let refusal: Refusal
}

/// The guard sees the registry as it is when it is asked, not as it was when the press came.
@Test(arguments: [
    ChangeCase(testDescription: "held", connected: [laptop, interface(1, heldByOther: true)], refusal: .heldByOther),
    ChangeCase(testDescription: "built in", connected: [laptop, interface(1, builtIn: true)], refusal: .builtIn),
    ChangeCase(testDescription: "two", connected: [laptop, clicker, interface(2, location: 2)], refusal: .ambiguous),
    ChangeCase(testDescription: "twins", connected: [laptop, clicker, interface(2)], refusal: .interfaceUnclear),
    ChangeCase(testDescription: "no clicker", connected: [laptop], refusal: .notConfirmed),
    ChangeCase(testDescription: "no keyboard", connected: [clicker], refusal: .noKeyboardProof),
])
func theGuardIsAskedBeforeAnExclusiveOpen(_ test: ChangeCase) throws {
    let world = World()
    world.start(try cleared(seizing))
    world.typeGo()
    world.send(pageDown.usage, 1, from: 1)
    world.connected = test.connected
    let readings = world.readings
    world.send(pageDown.usage, 0, from: 1)
    #expect(world.readings > readings)
    #expect(world.exclusiveOpens.isEmpty)
    #expect(world.openNow.isEmpty)
    #expect(world.count("done 2") == 1)
    #expect(world.records("3").map(\.tool) == [nil])
    #expect(world.records("3").first?.note == "refused: \(test.refusal.rawValue)")
}

@Test func aVirtualKeyboardProvesNothingForASeizeOrForLearning() throws {
    let virtual = interface(200, vendor: 5, product: 6, transport: "Virtual")
    for command in [seizing, learning] {
        let world = World()
        world.connected = [laptop, virtual, clicker]
        world.start(try cleared(command))
        world.typeGo(on: 200)
        #expect(world.openNow.isEmpty)
        #expect(world.count("done 2") == 1)
    }
    let world = World()
    world.connected = [laptop, virtual, clicker]
    world.start(try cleared(listening))
    world.typeGo(on: 200)
    world.press(pageDown.usage, from: 1)
    #expect(world.openNow == [1, 200])
}

@Test func theKeyboardOnTheClickersReceiverIsRefused() throws {
    for command in [seizing, listening] {
        let world = World()
        world.start(try cleared(command))
        world.typeGo(on: 1)
        #expect(world.openNow.isEmpty)
        #expect(world.count("done 2") == 1)
        #expect(world.exclusiveOpens.isEmpty)
    }
}

@Test func withoutTheProofOrThePressNothingIsSeized() throws {
    let world = World()
    world.start(try cleared(seizing))
    world.press(pageDown.usage, from: 1)
    #expect(world.exclusiveOpens.isEmpty)
    // The word on two keyboards at once.
    for usage in goKeys {
        world.press(usage, from: 100)
        world.press(usage, from: 1)
    }
    world.advance(0.4)
    world.press(pageDown.usage, from: 1)
    #expect(world.exclusiveOpens.isEmpty)
    world.typeGo()
    // The wrong key, and the laptop's.
    world.press(pageUp.usage, from: 1)
    world.press(pageDown.usage, from: 100)
    #expect(world.exclusiveOpens.isEmpty)
    world.press(pageDown.usage, from: 1)
    #expect(world.exclusiveOpens == [1])
}

@Test(arguments: [
    (OpenFailure.exclusiveAccess, nil as Bool?, "done 1"), (.notPrivileged, false, "done 1"),
    (.notPermitted, nil, "done 3"),
])
func aFailedSeizeIsClosedAtOnce(failure: OpenFailure, result: Bool?, code: String) throws {
    let world = World()
    world.whileOpening = { if case .exclusive = $0 { world.failures = [1: [failure]] } }
    _ = try seize(world)
    let tried = try #require(world.events.firstIndex(of: "open 1 exclusive"))
    #expect(world.events[tried + 1] == "close 1")
    #expect(world.openNow.isEmpty)
    #expect(world.exclusiveOpens == [1])
    #expect(world.records("3").map(\.tool) == [result])
    #expect(world.count(code) == 1)
}

@Test(arguments: [UInt64(1), 2])
func allInterfacesAreSeizedOrNone(failing: UInt64) throws {
    let world = World()
    world.connected = [laptop, clicker, consumerPart]
    world.whileOpening = { if case .exclusive = $0 { world.failures = [failing: [.notPrivileged]] } }
    _ = try seize(world, profile: twoParts)
    #expect(world.openNow.isEmpty)
    let note = try #require(world.records("3").first?.note)
    #expect(note.contains("not privileged 0xe00002c1") && note.contains("opened"))
}

@Test func anOpenThatEndsAfterTheRunIsClosed() throws {
    let world = World()
    world.connected = [laptop, clicker, consumerPart]
    world.whileOpening = { if case .exclusive = $0 { world.signal?(SIGINT) } }
    _ = try seize(world, profile: twoParts)
    // The second is not even tried.
    #expect(world.exclusiveOpens == [1])
    #expect(world.openNow.isEmpty)
}

@Test(arguments: [seizing, provingSeized(.time), proving(.time), listening])
func theOnlyOpenThatEndsAfterTheRunIsClosedToo(command: Command) throws {
    let world = World()
    world.start(try cleared(command))
    world.typeGo()
    world.send(pageDown.usage, 1, from: 1)
    world.whileOpening = { _ in world.signal?(SIGTERM) }
    world.send(pageDown.usage, 0, from: 1)
    #expect(world.openNow.isEmpty)
    #expect(world.records("3").isEmpty)
    #expect(world.count("done 1") == 1)
}

@Test func aHalfSeizeOnReturnIsUndoneBeforeTheRetry() throws {
    let world = World()
    world.connected = [laptop, clicker, consumerPart]
    _ = try seize(world, profile: twoParts)
    world.connect([laptop])
    world.failures = [8: [.notPrivileged]]
    world.connect([laptop, interface(7), consumerInterface(8)])
    #expect(world.exclusiveOpens == [1, 2, 7, 8])
    #expect(world.openNow == [100])
    world.advance(0.3)
    #expect(world.openNow == [7, 8, 100])
}

@Test func anInterfaceThatSentNothingIsLeftAlone() throws {
    let world = World()
    world.connected = [laptop, clicker, consumerPart]
    _ = try seize(world)
    #expect(world.exclusiveOpens == [1])
    for _ in 0..<10 { world.press(pageDown.usage, from: 1) }
    world.advance(60.2)
    #expect(world.records("4").first?.numbers[Record.notCapturedKey] == 1)
}

// MARK: The proven keyboard

@Test(arguments: [seizing, listening, learning, provingSeized(.time)])
func withoutTheProvenKeyboardEverythingIsReleased(command: Command) throws {
    let world = World()
    world.start(try cleared(command))
    world.prove()
    #expect(world.openNow == [1, 100])
    world.connect([clicker])
    #expect(world.openNow.isEmpty)
    #expect(world.count("done 1") == 1)
    #expect(world.records("0").allSatisfy { $0.fired == nil })
}

@Test func aKeyboardThatComesBackAtOnceWasStillLost() throws {
    let world = try seize()
    let again = interface(101, vendor: 0x0001, product: 0x0002, location: 9, transport: "FIFO", builtIn: true)
    #expect(GroupKey(of: again) == laptopKey)
    world.connect([again, clicker])
    #expect(world.openNow.isEmpty)
}

@Test func theProvenKeyboardIsLostWhileTheClickerIsAway() throws {
    let world = try seize()
    world.connect([laptop])
    world.connect([interface(7)])
    #expect(world.exclusiveOpens == [1])
    #expect(world.openNow.isEmpty)
}

// MARK: The records of an exit run

@Test(arguments: [proving(.time), provingSeized(.time)])
func theStartIsLoggedBeforeTheOpen(command: Command) throws {
    let world = World()
    world.start(try cleared(command))
    world.typeGo()
    let mark = world.events.count
    world.press(pageDown.usage, from: 1)
    let after = Array(world.events[mark...])
    let start = try #require(after.firstIndex(of: "record 0"))
    let open = try #require(after.firstIndex { $0.hasPrefix("open 1") })
    #expect(start < open)
    #expect(world.records[0].numbers == [Record.startedKey: 1])
    #expect(world.said.contains("After this run: clicker-spike note 0 --run \(world.id) yes|no"))
    // A run that is killed now has no end.
    #expect(exitRunState(world.records) == .noEnd)
    world.advance(10.2)
    #expect(exitRunState(world.records) == .noAnswer)
}

@Test(arguments: [proving(.time), provingSeized(.time)])
func aStartThatCannotBeLoggedOpensNothing(command: Command) throws {
    let world = World()
    world.logFails = { $0.numbers[Record.startedKey] == 1 }
    world.start(try cleared(command))
    world.typeGo()
    let mark = world.requests.count
    world.press(pageDown.usage, from: 1)
    #expect(world.requests.count == mark)
    #expect(world.openNow.isEmpty)
    #expect(world.count("done 1") == 1)
    #expect(world.records.isEmpty)
}

@Test func aRefusedExitRunLeavesNoRecord() throws {
    let world = World()
    world.connected = [laptop, interface(1, heldByOther: true)]
    _ = try seize(world, provingSeized(.time))
    #expect(world.records.isEmpty)
    #expect(world.count("done 2") == 1)
}

@Test func aRunThatEndsOtherwiseIsNotMeasured() throws {
    let world = try seize(World(), provingSeized(.time))
    world.connect([clicker])
    #expect(world.records("0").last?.numbers == [Record.endedOtherwiseKey: 1])
    #expect(exitRunState(world.records) == .notMeasured)
}

@Test func aClientThatIsNotSeenIsNotLoggedAsSeen() throws {
    let world = World()
    world.showsOurClient = false
    _ = try seize(world, provingSeized(.time))
    world.advance(10.2)
    #expect(exitRunState(world.records) == .notMeasured)
}

/// An exit under seize proves nothing if the clicker was not seized when it fired.
@Test(arguments: [
    (Exit.time, true, ExitRunState.noAnswer), (.time, false, .notMeasured), (.controlC, false, .notMeasured),
    (.stuck, false, .notMeasured),
])
func anExitWithoutTheSeizeIsNotMeasured(exit: Exit, isHeld: Bool, state: ExitRunState) throws {
    let world = try seize(World(), provingSeized(exit))
    if !isHeld { world.connect([laptop]) }
    if exit == .controlC { world.signal?(SIGINT) } else { world.advance(10.2) }
    #expect(world.openNow.isEmpty && world.count("block") == 0)
    #expect(exitRunState(world.records) == state)
    guard !isHeld else { return }
    let check = try #require(
        exitCheck(run: world.id, records: world.records, processStart: { _ in nil }, clientsLeft: { _ in 0 }))
    let note = try ownerNote(row: "0", run: nil, yes: true, pressed: nil, text: "", records: world.records)
    #expect(exitRunState(world.records + [check, note]) == .notMeasured)
    #expect(check.note.contains("the clicker was not seized when the exit fired"))
}

@Test func aRemovalThatWasNotReportedYetCountsToo() throws {
    let world = try seize(World(), provingSeized(.controlC))
    world.openOptionsOf[1] = nil
    world.signal?(SIGINT)
    #expect(exitRunState(world.records) == .notMeasured)
}

// MARK: Interfaces that differ only in their keys

@Test func theDescriptorTellsWhichKeyboardInterfaceIsSeized() throws {
    let world = World()
    world.connected = [laptop, clicker, interface(2, descriptor: "other keys")]
    _ = try seize(world)
    #expect(world.exclusiveOpens == [1])
}

@Test(arguments: ["clicker keys", nil])
func interfacesThatCannotBeToldApartAreNotSeized(descriptor: String?) throws {
    let twins = [interface(1, descriptor: descriptor), interface(2, descriptor: descriptor)]
    let world = World()
    world.connected = [laptop] + twins
    _ = try seize(world, profile: profile(senders: [twins[0]]))
    #expect(world.exclusiveOpens.isEmpty)
    #expect(world.records("3").first?.note == "refused: interfaceUnclear")
}

@Test func aChangedDescriptorOnReturnIsNotSeized() throws {
    let world = try seize()
    world.connect([laptop])
    world.connect([laptop, interface(7, descriptor: "other keys")])
    #expect(world.exclusiveOpens == [1])
    #expect(world.said.last == "Not seized again yet: interfaceMissing")
}

// MARK: The two limits

@Test func thePreparationEndsAfterAMinuteWithNothingEverSeized() throws {
    let world = World()
    world.start(try cleared(.seize(alias: "C1", exit: nil, RunOptions(seconds: 300))))
    #expect(world.said.last?.hasSuffix("You have 60 s.") == true)
    world.typeGo()
    world.advance(59.4)
    #expect(world.openNow == [1, 100])
    world.advance(0.4)
    #expect(world.openNow.isEmpty)
    #expect(world.exclusiveOpens.isEmpty)
}

@Test func theLongestRunHoldsTheClickerOnlyWithinItsSeconds() throws {
    let world = World()
    world.start(try cleared(.seize(alias: "C1", exit: nil, RunOptions(seconds: 300))))
    world.advance(55)
    world.whileOpening = { _ in
        // Not before the second limit runs.
        if world.requests.last?.options == 1 { #expect(world.said.contains { $0.hasPrefix("Your keyboard") }) }
    }
    world.prove()
    let from = world.steady
    #expect(world.exclusiveOpens == [1])
    #expect(world.said.contains("Open exclusively for 300 s."))
    world.advance(150)
    world.connect([laptop])
    world.connect([laptop, interface(7)])
    #expect(world.openOptionsOf[7] == 1)
    // The return does not start the limit again.
    while !world.openNow.isEmpty, world.steady < 1000 { world.advance(0.1) }
    #expect(world.steady - from <= 300.2)
}

// MARK: Seizing again

@Test func aClickerThatComesBackIsSeizedAgain() throws {
    let world = try seize()
    world.connect([laptop])
    #expect(world.openNow == [100])
    world.advance(5)
    world.connect([laptop, interface(7, location: 3)])
    #expect(world.exclusiveOpens == [1, 7])
    #expect(world.openOptionsOf == [7: 1, 100: 0])
    world.press(pageDown.usage, from: 7)
    world.advance(60)
    #expect(world.records("9").first?.tool == true)
    #expect(world.records("9").first?.numbers[Record.reacquireMsKey] == 0)
}

@Test(arguments: [
    ([laptop, interface(7, heldByOther: true)], false as Bool?), ([laptop, interface(7, builtIn: true)], false),
    ([laptop, interface(7), interface(8, location: 2)], false), ([laptop, consumerPart], nil), ([laptop], nil),
])
func theGuardDecidesOnReturn(connected: [Interface], result: Bool?) throws {
    let world = try seize()
    world.connect([laptop])
    world.connect(connected)
    #expect(world.exclusiveOpens == [1])
    world.advance(60.2)
    #expect(world.records("9").map(\.tool) == [result])
}

@Test func theGuardIsAskedAnewBeforeEachRetry() throws {
    let world = try seize()
    world.connect([laptop])
    world.failures = [7: [.exclusiveAccess, .exclusiveAccess]]
    world.connect([laptop, interface(7)])
    #expect(world.exclusiveOpens == [1, 7])
    #expect(world.openNow == [100])
    // Before the retry, another program takes it.
    world.connected = [laptop, interface(7, heldByOther: true)]
    let readings = world.readings
    world.advance(0.3)
    #expect(world.readings > readings)
    #expect(world.exclusiveOpens == [1, 7])
    #expect(world.said.last == "Not seized again yet: heldByOther")
}

@Test func fiveFailedOpensEndTheRun() throws {
    let world = try seize()
    world.connect([laptop])
    world.failures = [7: Array(repeating: .exclusiveAccess, count: 9)]
    world.connect([laptop, interface(7)])
    world.advance(3)
    #expect(world.exclusiveOpens == [1, 7, 7, 7, 7, 7])
    #expect(world.openNow.isEmpty)
    #expect(world.count("done 1") == 1)
}

/// It came back and was not seized: the clearest failure of row 9. What was measured before is kept.
@Test func givingUpOnTheSeizeIsAResult() throws {
    let world = try seize()
    for _ in 0..<12 { world.press(pageDown.usage, from: 1) }
    world.press(key(0x04), from: 100)
    world.connect([laptop])
    world.failures = [7: Array(repeating: .exclusiveAccess, count: 9)]
    world.connect([laptop, interface(7)])
    world.advance(3)
    #expect(world.records.map(\.row) == ["3", "4", "5", "6", "7", "9"])
    #expect(world.records("9").first?.tool == false)
    #expect(world.records("9").first?.note.contains("exclusive access") == true)
    #expect(world.records("4").first?.tool == true && world.records("5").first?.tool == true)
    #expect(world.records("6").first?.numbers == [Record.pressesKey: 12])
    #expect(world.count("done 1") == 1)
}

struct ReturnCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// What the registry shows, each for ten seconds. Then the clicker is whole again, or it stays as it is.
    let steps: [[Interface]]
    var returns = true
    let result: Bool?
}

/// Row 9 counts from the arrival, never the time away.
@Test(arguments: [
    ReturnCase(testDescription: "gone at once", steps: [[laptop]], result: true),
    ReturnCase(testDescription: "gone in two steps", steps: [[laptop, consumerPart], [laptop]], result: true),
    ReturnCase(testDescription: "one interface stays", steps: [[laptop, consumerPart]], result: true),
    ReturnCase(
        testDescription: "one stays, held by another program",
        steps: [[laptop, consumerInterface(heldByOther: true)]], result: true),
    ReturnCase(
        testDescription: "refused, then gone",
        steps: [[laptop], [laptop, interface(7, heldByOther: true), consumerInterface(8)], [laptop]], result: true),
    ReturnCase(
        testDescription: "refused, then one of two gone",
        steps: [
            [laptop], [laptop, interface(7, heldByOther: true), consumerInterface(8)], [laptop, consumerInterface(8)],
        ], result: true),
    ReturnCase(
        testDescription: "refused, then gone for good",
        steps: [[laptop], [laptop, interface(7, heldByOther: true), consumerInterface(8)], [laptop]], returns: false,
        result: nil),
    ReturnCase(
        testDescription: "one stays, held by another program, for good",
        steps: [[laptop, consumerInterface(heldByOther: true)]], returns: false, result: nil),
])
func theReconnectTimeLeavesOutTheTimeAway(_ test: ReturnCase) throws {
    let world = World()
    world.connected = [laptop, clicker, consumerPart]
    _ = try seize(world, profile: twoParts)
    for step in test.steps {
        world.connect(step)
        world.advance(10)
    }
    if test.returns {
        // Its two interfaces come one after the other.
        let second = test.steps.last?.first { $0.primary == consumerPrimary }?.registryID ?? 22
        world.connect([laptop, interface(21)])
        world.advance(0.3)
        world.connect([laptop, interface(21), consumerInterface(second)])
        #expect(world.openNow == [21, second, 100])
    }
    world.advance(60)
    #expect(world.records("9").map(\.tool) == [test.result])
    let ms = world.records("9").first?.numbers[Record.reacquireMsKey]
    if test.returns { #expect(try #require(ms) < 301) } else { #expect(ms == nil) }
}

/// The time a refused clicker is there does count.
@Test func theTimeBeforeTheGuardAgreesCounts() throws {
    let world = try seize()
    world.connect([laptop])
    world.connect([laptop, interface(7, heldByOther: true)])
    world.advance(5)
    world.connect([laptop, interface(7)])
    world.advance(60)
    #expect(try #require(world.records("9").first?.numbers[Record.reacquireMsKey]) > 4900)
}

@Test func theOtherInterfaceIsClosedAndWaitedFor() throws {
    let world = World()
    world.connected = [laptop, clicker, consumerPart]
    _ = try seize(world, profile: twoParts)
    #expect(world.openNow == [1, 2, 100])
    world.connect([laptop, consumerPart])
    #expect(world.openNow == [100])
    world.connect([laptop, consumerPart, interface(7)])
    #expect(world.openNow == [2, 7, 100])
    #expect(world.exclusiveOpens == [1, 2, 2, 7])
}

// MARK: Results

@Test func aSeizeCountsPressesAndTheKeysOfTheLaptop() throws {
    let world = try seize()
    for _ in 0..<12 {
        world.advance(0.5)
        world.press(pageDown.usage, from: 1)
        world.press(key(0x04), from: 100)
    }
    world.press(pageUp.usage, from: 100)
    // Twice within 250 ms.
    world.press(pageDown.usage, from: 1)
    world.advance(60)
    #expect(world.records("4").first?.tool == true)
    #expect(world.records("4").first?.numbers == [Record.pressesKey: 13, Record.keyboardLearnedKey: 1])
    #expect(world.records("5").first?.numbers == [Record.keyboardDownsKey: 13])
    #expect(world.records("6").first?.numbers == [Record.pressesKey: 13])
    let latency = try #require(world.records("7").first?.numbers)
    #expect(latency[Record.p95MsKey] == 2 && latency[Record.doubleFiresKey] == 1)
    #expect(world.records.allSatisfy { $0.condition.name == "C1/USB/user/none" })
    #expect(world.records("9").isEmpty)
}

@Test func tooLittleIsNotMeasured() throws {
    let world = try seize()
    world.advance(60.2)
    #expect(world.records.filter { $0.row != "3" }.map(\.tool) == [nil, nil, nil, nil])
}

@Test func anUnseenClientFailsTheSeizeRow() throws {
    let world = World()
    world.showsOurClient = false
    _ = try seize(world)
    #expect(world.records("3").map(\.tool) == [false])
}

@Test func listeningGoesOnAfterTheClickerSlept() throws {
    let world = World()
    world.start(try cleared(.listen(alias: "C1", mapped: false, RunOptions(seconds: 300))))
    world.prove()
    world.press(pageDown.usage, from: 1)
    world.connect([laptop])
    world.advance(100)
    world.connect([laptop, interface(7)])
    for _ in 0..<5 { world.press(pageDown.usage, from: 7) }
    world.advance(201)
    #expect(world.records("7").first?.numbers[Record.pressesKey] == 6)
    #expect(world.records("8").first?.numbers == [Record.pressesKey: 5, Record.deviceLeftKey: 1])
    #expect(world.exclusiveOpens.isEmpty)
}

private func returning(failures: Int) throws -> World {
    let world = World()
    world.start(try cleared(.listen(alias: "C1", mapped: false, RunOptions(seconds: 120))))
    world.prove()
    world.connect([laptop])
    world.advance(5)
    world.failures = [7: Array(repeating: .exclusiveAccess, count: failures)]
    world.connect([laptop, interface(7)])
    return world
}

@Test func aFailedReopenIsReportedAndTriedAgain() throws {
    let world = try returning(failures: 2)
    #expect(world.said.last?.hasPrefix("The clicker is back but cannot be opened: exclusive access") == true)
    #expect(world.openNow == [100])
    world.advance(0.5)
    #expect(world.openNow == [7, 100])
    #expect(world.said.last == "The clicker is back.")
    #expect(world.exclusiveOpens.isEmpty)
}

/// Without a tool result the row stays `not run`, whatever the owner answers.
@Test(arguments: [(0, 0, true as Bool?), (0, 5, true), (2, 0, nil), (2, 5, nil), (9, 0, nil)])
func aFailedReopenNeverReadsAsLostPresses(failures: Int, presses: Int, result: Bool?) throws {
    let world = try returning(failures: failures)
    world.advance(2)
    for _ in 0..<presses { world.press(pageDown.usage, from: 7) }
    world.advance(120)
    let record = try #require(world.records("8").first)
    #expect(world.records("8").count == 1 && record.tool == result)
    #expect(record.numbers[Record.pressesKey] == Double(presses))
    // The fifth failure ends the run.
    #expect(world.count(failures == 9 ? "done 1" : "done 0") == 1)
    let no = try ownerNote(row: "8", run: nil, yes: false, pressed: 5, text: "", records: world.records)
    let expected: Verdict = result == nil ? .notRun : .no
    #expect(verdict(row: "8", condition: record.condition, records: world.records + [no]) == expected)
}

@Test func aClickerThatIsRefusedOnReturnIsNotMeasured() throws {
    let world = World()
    world.start(try cleared(listening))
    world.prove()
    world.connect([laptop])
    world.connect([laptop, interface(7), interface(8, location: 2)])
    #expect(world.said.last == "The clicker is back but not opened: ambiguous")
    world.advance(60.2)
    #expect(world.records("8").map(\.tool) == [nil])
}

@Test func aClickerThatStaysAwayIsNotMeasured() throws {
    let world = World()
    world.start(try cleared(listening))
    world.prove()
    world.connect([laptop])
    world.advance(60.2)
    #expect(world.records("8").map(\.tool) == [nil])
}

@Test func aControlRunWithoutAPauseHasNoRowEight() throws {
    let world = World()
    world.start(try cleared(listening))
    world.prove()
    world.advance(30)
    world.press(pageDown.usage, from: 1)
    world.advance(31)
    #expect(world.records.map(\.row) == ["7"])
}

@Test(arguments: [(5, true, true as Bool?), (4, true, nil), (5, false, nil)])
func aMappedRunWritesRowElevenOnly(presses: Int, atTheEnd: Bool, result: Bool?) throws {
    let world = World()
    world.start(try cleared(.listen(alias: "C1", mapped: true, RunOptions()), mapping: true))
    world.prove()
    for _ in 0..<presses { world.press(pageDown.usage, from: 1) }
    world.mapping = atTheEnd
    world.advance(60.2)
    #expect(world.records.map(\.row) == ["11"])
    #expect(world.records.first?.tool == result)
    #expect(world.records.first?.condition.route == "mapping")
}

@Test func aMappingThatHidesTheKeyFailsRowEleven() throws {
    let world = World()
    world.start(try cleared(.listen(alias: "C1", mapped: true, RunOptions()), mapping: true))
    world.typeGo()
    world.press(key(0x6F), from: 1)
    world.advance(61)
    #expect(world.records.map(\.row) == ["11"])
    #expect(world.records.first?.tool == false)
}

// MARK: Learning

@Test func learningAClicker() throws {
    let world = World()
    world.start(try cleared(learning))
    world.prove()
    for chord in [pageDown, pageUp] { for _ in 0..<3 { world.press(chord.usage, from: 1) } }
    // Not for Next or Previous, but for Black.
    world.session.line("skip")
    world.send(pageDown.usage, 1, from: 1)
    world.advance(2.1)
    world.press(blackKey.usage, from: 1)
    world.send(pageDown.usage, 0, from: 1)
    #expect(world.saved == nil)
    world.advance(1)
    let saved = try #require(world.saved)
    #expect(saved.mapping == [pageDown: .next, pageUp: .previous, blackKey: .other])
    #expect(saved.holdNext == [blackKey])
    #expect(saved.senders == [InterfaceShape(of: clicker)])
    #expect(world.records.map(\.row) == ["1", "2"])
    #expect(world.records.allSatisfy { $0.tool == true && $0.condition.name == "C1/USB/shared/none" })
    #expect(world.openNow.isEmpty)
    #expect(world.events.last == "done 0")
    #expect(world.exclusiveOpens.isEmpty)
}

@Test func theSameKeyOnTwoButtonsIsNotLearned() throws {
    let world = World()
    world.start(try cleared(learning))
    world.prove()
    for _ in 0..<6 { world.press(pageDown.usage, from: 1) }
    world.session.line("skip")
    world.session.line("skip")
    #expect(world.saved == nil)
    #expect(world.records("2").map(\.tool) == [false])
    #expect(world.openNow.isEmpty)
}

@Test func onlyBlackAndTheHoldCanBeSkipped() throws {
    let world = World()
    world.start(try cleared(learning))
    world.prove()
    for _ in 0..<9 { world.session.line("skip") }
    #expect(world.said.last == "Press Next 3 times.")
}

// MARK: Seen from outside

@Test(arguments: [
    (DeviceClient(pid: 7, options: 0, opened: true), false), (DeviceClient(pid: 7, options: 1, opened: true), true),
    (DeviceClient(pid: 7, options: nil, opened: true), true), (DeviceClient(pid: 7, options: nil, opened: nil), true),
    (DeviceClient(pid: 7, options: nil, opened: false), false),
    (DeviceClient(pid: nil, options: 1, opened: true), true),
    (DeviceClient(pid: 7, options: 0x10001, opened: true), true),
    (DeviceClient(pid: ownPID, options: 1, opened: true), false),
])
func anExclusiveClientOfAnotherProcessHolds(client: DeviceClient, holds: Bool) {
    #expect(isHeldByOther([DeviceClient(pid: 8, options: 0, opened: true), client], ownPID: ownPID) == holds)
}

@Test func theCreatorOfAClientIsRead() {
    let client = DeviceClient(creator: "pid 12, some name", options: 1, opened: true, shutOut: false)
    #expect(client.pid == 12 && client.name == "some name")
    #expect(DeviceClient(creator: "something else", options: 0, opened: true, shutOut: nil).pid == nil)
}

@Test(arguments: [
    ("RegistryID  Key  Value\n1  UserKeyMapping   (null)\n", false as Bool?),
    ("RegistryID  Key  Value\n1  UserKeyMapping   (\n)\n", false),
    ("1  UserKeyMapping   (\n  {\n  HIDKeyboardModifierMappingSrc = 2;\n }\n)", true),
    ("", nil),
])
func theMappingIsReadFromHidutil(output: String, isSet: Bool?) {
    #expect(mappingIsSet(output) == isSet)
}

struct CheckCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var state = ExitRunState.noAnswer
    /// Seconds after the start of the run at which a process with that id started.
    var process: Double?
    var clients = 0
    let result: Bool?
}

@Test(arguments: [
    CheckCase(testDescription: "gone", result: true),
    CheckCase(testDescription: "alive", process: -1, result: false),
    CheckCase(testDescription: "a client is left", clients: 1, result: false),
    CheckCase(testDescription: "the number was used again", process: 60, clients: 1, result: true),
    CheckCase(testDescription: "no end", state: .noEnd, result: false),
    CheckCase(testDescription: "not seen", state: .notMeasured, result: nil),
])
func theOutsideCheckOfAnExit(_ test: CheckCase) throws {
    let run = "20260101-120000-000-42-exits"
    let records = exitRun("shared/time", test.state, run: run, at: 1000)
    let check = try #require(
        exitCheck(
            run: run, records: records,
            processStart: { pid in
                #expect(pid == ownPID)
                return test.process.map { Date(timeIntervalSince1970: 1000 + $0) }
            }, clientsLeft: { _ in test.clients }))
    #expect(check.tool == test.result)
    #expect(check.condition.route == "shared/time" && check.run == run && check.owner == nil)
}

@Test func aRunIsPassedAfterBothHalvesOfTheAnswer() throws {
    let world = World()
    world.start(try cleared(proving(.time)))
    world.prove()
    world.advance(10.2)
    let check = try #require(
        exitCheck(run: world.id, records: world.records, processStart: { _ in nil }, clientsLeft: { _ in 0 }))
    let note = try ownerNote(row: "0", run: nil, yes: true, pressed: nil, text: "", records: world.records)
    #expect(exitRunState(world.records + [check, note]) == .passed)
    #expect(exitCheck(run: "other", records: world.records, processStart: { _ in nil }, clientsLeft: { _ in 0 }) == nil)
}

@Test func noRealDeviceIsAHole() {
    let mouse = interface(3, vendor: 9, primary: mousePrimary, usages: [mousePrimary], elements: [])
    #expect(guardHoles([laptop, clicker, consumerPart, mouse]).isEmpty)
}

// MARK: Files

@Test func onlyRegularFilesAreRead() throws {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "clicker-\(ProcessInfo.processInfo.globallyUniqueString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let runs = folder.appending(path: "runs", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
    try Data("12345".utf8).write(to: runs.appending(path: "C1.json"))
    #expect(try readSafely("C1.json", in: runs, maximum: 5) == Data("12345".utf8))
    #expect(try readSafely("C1.json", in: runs, maximum: 2).count == 3)

    try FileManager.default.createSymbolicLink(
        at: runs.appending(path: "C2.json"), withDestinationURL: runs.appending(path: "C1.json"))
    #expect(throws: POSIXError(.ELOOP)) { try readSafely("C2.json", in: runs, maximum: 5) }
    #expect(mkfifo(runs.appending(path: "C3.json").path, 0o600) == 0)
    #expect(throws: POSIXError(.EFTYPE)) { try readSafely("C3.json", in: runs, maximum: 5) }
    #expect(throws: POSIXError(.ENOENT)) { try readSafely("C4.json", in: runs, maximum: 5) }

    let link = folder.appending(path: "link", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: runs)
    #expect(throws: POSIXError.self) { try readSafely("C1.json", in: link, maximum: 5) }

    // A log that cannot be read safely is an error, not a missing run.
    try FileManager.default.createSymbolicLink(
        at: runs.appending(path: "x.jsonl"), withDestinationURL: runs.appending(path: "C1.json"))
    #expect(throws: POSIXError.self) { try RunLog.read(directory: runs) }
}

// MARK: The source

private let sourceFolder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: "Sources")

private func source(of folder: URL) throws -> String {
    try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        .map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
}

/// So the exit harness cannot open a device, create a tap or ask for a permission.
@Test(arguments: ["ClickerKit", "SpikeRun", "exit-harness"])
func onlyTheToolItselfCanReachADevice(target: String) throws {
    let text = try source(of: sourceFolder.appending(path: target))
    let imports = Set(text.split(separator: "\n").filter { $0.contains(/^\s*(@\w+\s+)*(public\s+)?import\s/) })
    #expect(!imports.isEmpty)
    #expect(imports.isSubset(of: ["import ClickerKit", "import Foundation", "import SpikeRun"]))
    #expect(!text.contains("dlopen") && !text.contains("dlsym"))
}

/// The tool itself is not under test, so this counts what must be there once, or not at all.
@Test func thereIsOnePlaceThatOpensADevice() throws {
    let text = try source(of: sourceFolder)
    func count(_ part: String) -> Int { text.components(separatedBy: part).count - 1 }
    #expect(count("IOHIDDeviceOpen(") == 1)
    #expect(count("kIOHIDOptionsTypeSeizeDevice") == 1)
    #expect(count("openOptions(request, seize: IOOptionBits(kIOHIDOptionsTypeSeizeDevice))") == 1)
    #expect(count("IOHIDManagerOpen") == 0)
    #expect(count("IOHIDDeviceCopyMatchingElements") == 0)
    #expect(count("IOHIDRequestAccess(") == 1)
    // Made in one place only: `granted`, from the guard's answer.
    #expect(count("SeizePermit(") == 0)
    #expect(count("map(SeizePermit.init)") == 2)
}
