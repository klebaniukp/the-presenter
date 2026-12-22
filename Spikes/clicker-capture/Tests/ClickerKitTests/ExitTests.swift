import Foundation
import Testing

@testable import ClickerKit

// MARK: The time limit

@Test(arguments: [Int.min, -1, 0, 1, 4, 301, 3600, Int.max])
func aTimeLimitOutsideTheRangeDoesNotExist(seconds: Int) {
    #expect(TimeLimit(seconds: seconds) == nil)
    let error = #expect(throws: Stop.self) {
        try cleared(.seize(alias: "C1", exit: nil, RunOptions(seconds: seconds)))
    }
    #expect(error?.code == 2)
}

@Test func theStandardLimitIsAMinute() {
    #expect(TimeLimit.standard.seconds == 60)
    #expect(RunOptions().seconds == 60)
    #expect(TimeLimit(seconds: 5)?.seconds == 5 && TimeLimit(seconds: 300)?.seconds == 300)
}

@Test(arguments: [5, 60, 300])
func theTimeLimitReleases(seconds: Int) throws {
    let world = World()
    world.start(try cleared(.seize(alias: "C1", exit: nil, RunOptions(seconds: seconds))))
    world.prove()
    #expect(world.openNow == [1, 100])
    world.advance(Double(seconds) - 0.3)
    #expect(world.openNow == [1, 100])
    world.advance(0.5)
    #expect(world.openNow.isEmpty)
    #expect(world.count("done 0") == 1)
    #expect(world.count("_exit") == 0)
}

@Test func theProofHasALimitOfItsOwn() throws {
    let world = World()
    world.start(try cleared(listening))
    world.advance(61)
    #expect(world.openNow.isEmpty)
    #expect(world.events.last == "done 1")
}

@Test func theTimeOfDayCannotExtendTheLimitAndSleepCountsTowardsIt() throws {
    let back = World()
    back.start(try cleared(seizing))
    back.prove()
    back.wallOffset = -3600
    back.advance(60.2)
    #expect(back.openNow.isEmpty)

    let asleep = World()
    asleep.start(try cleared(seizing))
    asleep.prove()
    asleep.steady += 3600
    asleep.sleptSeconds = 3600
    asleep.advance(0.1)
    #expect(asleep.openNow.isEmpty)
    // It ended by the limit: the watchdog did not take the sleep for a stuck thread.
    #expect(asleep.count("_exit") == 0)
}

// MARK: The signals

@Test func everySignalHasARule() {
    #expect(SignalRules.endAtOnce == [SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE])
    #expect(SignalRules.ignored == [SIGTSTP, SIGTTIN, SIGTTOU])
    #expect(SignalRules.handled == [SIGINT, SIGTERM, SIGHUP])
}

@Test(arguments: [
    (SIGINT, Exit.controlC, provingSeized(.controlC)), (SIGTERM, .terminate, proving(.terminate)),
    (SIGHUP, .hangup, provingSeized(.hangup)),
])
func eachSignalReleasesOnce(number: Int32, exit: Exit, command: Command) throws {
    let world = World()
    world.start(try cleared(command))
    world.prove()
    #expect(world.openNow == [1, 100])
    let closedBefore = world.count("close 1")
    world.signal?(number)
    #expect(world.openNow.isEmpty)
    for other in SignalRules.handled { world.signal?(other) }
    world.advance(0.5)
    #expect(world.count("close 1") == closedBefore + 1)
    #expect(world.count("close 100") == 1)
    #expect(world.records("0").compactMap(\.fired) == [exit])
    #expect(world.events.filter { $0.hasPrefix("done") } == ["done 0"])

    // Nothing is opened again.
    let requests = world.requests.count
    world.connect([laptop, interface(7)])
    world.press(pageDown.usage, from: 1)
    #expect(world.requests.count == requests)
}

@Test func theExitsAreArmedBeforeAnythingIsOpened() throws {
    let world = World()
    world.whileOpening = { _ in
        #expect(world.signal != nil && world.timer != nil && world.beats.count == 2)
    }
    world.start(try cleared(seizing))
    #expect(world.events == ["signals", "timer", "beats main", "beats capture", "open 100", "open 1"])
}

@Test func aSignalBeforeTheFirstOpenOpensNothing() throws {
    let world = World()
    let session = world.start(try cleared(seizing))
    world.signal?(SIGINT)
    let requests = world.requests.count
    session.start()
    #expect(world.requests.count == requests)
}

@Test func howItEndedIsLoggedBeforeTheRelease() throws {
    let world = World()
    world.start(try cleared(proving(.controlC)))
    world.prove()
    let mark = world.events.count
    world.signal?(SIGINT)
    #expect(world.events[mark...].first == "record 0")
}

// MARK: The watchdog

@Test(arguments: [
    (Watched.main, provingSeized(.time)), (.capture, provingSeized(.time)),
    (.main, tapping(swallow: true, exit: .time)), (.capture, tapping(swallow: true, exit: .time)),
    (.tap, tapping(swallow: true, exit: .time)),
])
func aSilentThreadForcesTheEnd(thread: Watched, command: Command) throws {
    let world = World()
    world.hasTap = true
    world.start(try cleared(command))
    world.prove()
    world.stuck = [thread]
    world.advance(1.8)
    #expect(world.count("_exit") == 0)
    world.advance(0.4)
    #expect(world.count("_exit") == 1)
    #expect(world.records("0").compactMap(\.fired) == [.stuck])
    world.advance(1)
    #expect(world.count("_exit") == 1)
}

@Test func aReleaseThatHangsIsForcedAfterASecond() throws {
    let world = World()
    world.start(try cleared(provingSeized(.controlC)))
    world.prove()
    world.stuck = [.capture]
    world.signal?(SIGINT)
    world.advance(0.8)
    #expect(world.count("_exit") == 0)
    world.advance(0.4)
    #expect(world.count("_exit") == 1)
}

@Test func aProcessThatHangsAfterTheReleaseIsForcedToo() throws {
    let world = World()
    world.start(try cleared(proving(.controlC)))
    world.prove()
    world.signal?(SIGINT)
    world.stuck = [.capture, .main]
    world.advance(4.8)
    #expect(world.count("_exit") == 0)
    world.advance(0.4)
    #expect(world.count("_exit") == 1)
    // The exit worked: the run is not marked as stuck.
    #expect(world.records("0").compactMap(\.fired) == [.controlC])
}

@Test func aLogThatHangsDoesNotStopTheForcedEnd() {
    let world = World()
    let never = DispatchSemaphore(value: 0)
    _ = ExitGuard.armed(clock: world, sources: world, logStuck: { never.wait() }, release: {})
    world.stuck = [.main]
    world.advance(2.2)
    #expect(world.count("_exit") == 1)
    never.signal()
}

@Test func aForcedEndOfAnOrdinaryRunLeavesNoExitRecord() throws {
    let world = World()
    world.start(try cleared(seizing))
    world.prove()
    world.stuck = [.capture]
    world.advance(2.2)
    #expect(world.count("_exit") == 1)
    #expect(world.records("0").isEmpty)
}

// MARK: The exits that are made to happen

@Test func stuckIsEndedByTheWatchdog() throws {
    let world = World()
    world.start(try cleared(provingSeized(.stuck)))
    world.prove()
    world.advance(0.8)
    #expect(world.count("block") == 0)
    world.advance(2.6)
    #expect(world.count("block") == 1)
    #expect(world.count("_exit") == 1)
    #expect(world.records("0").last?.fired == .stuck)
    #expect(exitRunState(world.records) == .noAnswer)
}

@Test func aCrashIsLoggedFirst() throws {
    let world = World()
    world.start(try cleared(proving(.crash)))
    world.prove()
    world.advance(1.1)
    #expect(world.events.suffix(2) == ["record 0", "crash"])
    #expect(world.records("0").last?.fired == .crash)
}
