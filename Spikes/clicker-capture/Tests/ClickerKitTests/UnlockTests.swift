import Foundation
import Testing

@testable import ClickerKit

private let shared = ["time", "control-c", "terminate", "hangup", "stuck", "crash"].map { "shared/\($0)" }
private let seizedUser = ["time", "stuck", "control-c", "hangup"].map { "seized-user/\($0)" }
private let seizedRoot = ["time", "stuck", "control-c", "hangup"].map { "seized-root/\($0)" }
private let tapped = ["tap/time", "tap/stuck"]

private func lines(_ routes: [String], clicker: String = "C1", transport: String = "USB", env: String = "none")
    -> [Record]
{
    routes.flatMap { exitRun($0, clicker: clicker, transport: transport, env: env) }
}

private func seize(_ seconds: Int, exit: Exit? = nil) -> Command {
    .seize(alias: "C1", exit: exit, RunOptions(seconds: seconds))
}

private func swallow(_ seconds: Int, exit: Exit? = nil) -> Command {
    .tap(alias: "C1", swallow: true, exit: exit, RunOptions(seconds: seconds))
}

private func locks(_ command: Command, asRoot: Bool = false, _ records: [Record]) -> [Lock] {
    locked(command, asRoot: asRoot, clicker: "C1", transport: "USB", records: records)
}

/// The routes of the lines that are not proven.
private func unproven(_ command: Command, asRoot: Bool = false, _ records: [Record]) -> [String] {
    locks(command, asRoot: asRoot, records).map(\.route)
}

@Test(arguments: [
    Command.learn(alias: "C1", RunOptions()), .exits(alias: "C1", .time, RunOptions()),
    .listen(alias: "C1", mapped: false, RunOptions(seconds: 300)),
    .tap(alias: "C1", swallow: false, exit: nil, RunOptions(seconds: 300)),
])
func sharedOpensNeedNothing(command: Command) {
    #expect(unproven(command, []).isEmpty)
}

@Test(arguments: [seize(10), seize(5, exit: .time), swallow(10), swallow(10, exit: .stuck)])
func upToTenSecondsNeedsTheSharedExits(command: Command) {
    #expect(unproven(command, []) == shared)
    // Any clicker, transport and env.
    #expect(unproven(command, lines(shared, clicker: "C9", transport: "Bluetooth", env: "options")).isEmpty)
    for route in shared {
        #expect(unproven(command, lines(shared.filter { $0 != route })) == [route])
    }
}

struct LongRun: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let command: Command
    var asRoot = false
    let needed: [String]
}

@Test(arguments: [
    LongRun(testDescription: "seize as the user", command: seize(11), needed: seizedUser),
    LongRun(testDescription: "seize as root", command: seize(11), asRoot: true, needed: seizedRoot),
    LongRun(testDescription: "swallowing tap", command: swallow(11), needed: tapped),
])
func overTenSecondsAlsoNeedsItsOwnExits(_ test: LongRun) {
    let proven = lines(shared)
    #expect(unproven(test.command, asRoot: test.asRoot, []) == shared + test.needed)
    #expect(unproven(test.command, asRoot: test.asRoot, proven) == test.needed)
    #expect(unproven(test.command, asRoot: test.asRoot, proven + lines(test.needed)).isEmpty)
    #expect(unproven(test.command, asRoot: test.asRoot, lines(test.needed)) == shared)
    for route in test.needed {
        let others = proven + lines(test.needed.filter { $0 != route })
        #expect(unproven(test.command, asRoot: test.asRoot, others) == [route])
    }
    // Another clicker, transport or env does not count.
    for foreign in [
        lines(test.needed, clicker: "C2"), lines(test.needed, transport: "Bluetooth"),
        lines(test.needed, env: "options"),
    ] {
        #expect(unproven(test.command, asRoot: test.asRoot, proven + foreign) == test.needed)
    }
}

@Test func linesOfTheUserNeverUnlockRoot() {
    let records = lines(shared + seizedUser)
    #expect(unproven(seize(11), records).isEmpty)
    #expect(unproven(seize(11), asRoot: true, records) == seizedRoot)
    #expect(unproven(seize(11), lines(shared + seizedRoot)) == seizedUser)
}

private let everything = lines(shared + seizedUser + seizedRoot + tapped)
private let notPassed: [ExitRunState] = [.failed, .noEnd, .notMeasured, .noAnswer]

struct Target: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let command: Command
    var asRoot = false
}

@Test(
    arguments: [
        Target(testDescription: "shared/stuck", command: seize(10)),
        Target(testDescription: "seized-root/hangup", command: seize(11), asRoot: true),
        Target(testDescription: "seized-user/control-c", command: seize(11)),
        Target(testDescription: "tap/time", command: swallow(11)),
    ], notPassed)
func aNewerRunThatHasNotPassedLocks(target: Target, state: ExitRunState) {
    let route = target.testDescription
    #expect(unproven(target.command, asRoot: target.asRoot, everything).isEmpty)
    let later = everything + exitRun(route, state, at: 30)
    let condition = Condition(clicker: "C1", transport: "USB", route: route, env: "none")
    let run = "C1-\(route.replacing("/", with: "-"))-USB-none-30"
    #expect(
        locks(target.command, asRoot: target.asRoot, later)
            == [Lock(route: route, condition: condition, run: run, state: state)])
    #expect(unproven(target.command, asRoot: target.asRoot, later + exitRun(route, at: 50)).isEmpty)
}

@Test(arguments: notPassed)
func theSharedLineOfAnotherClickerLocksToo(state: ExitRunState) {
    let theirs = exitRun("shared/stuck", state, clicker: "C2", transport: "Bluetooth", env: "options", at: 5)
    let found = locks(seize(10), lines(shared) + theirs)
    #expect(found.map(\.route) == ["shared/stuck"])
    #expect(found.first?.condition?.clicker == "C2")
    #expect(found.first?.state == state)
    // Their other lines are theirs alone.
    let own = exitRun("seized-user/time", state, clicker: "C2", at: 30)
    #expect(unproven(seize(11), everything + own).isEmpty)
}

@Test func aPassWithARemarkCounts() {
    #expect(unproven(seize(10), lines(shared) + exitRun("shared/stuck", at: 30, text: "slow")).isEmpty)
}

@Test func halfAnAnswerIsNoPass() {
    let complete = exitRun("shared/stuck", at: 30)
    let withoutOwner = complete.filter { $0.owner == nil }
    let withoutTool = complete.filter { $0.tool == nil }
    for half in [withoutOwner, withoutTool] {
        #expect(locks(seize(10), lines(shared) + half).map(\.state) == [.noAnswer])
    }
}

/// A run that the guard refused, or that stopped before the start record, held nothing.
@Test func aRunThatNeverStartedChangesNothing() {
    let refused = exitRun("shared/stuck", .failed, at: 30).filter { $0.numbers[Record.startedKey] == nil }
    #expect(unproven(seize(10), lines(shared) + refused).isEmpty)
    let unstarted = exitRun("shared/stuck").filter { $0.numbers[Record.startedKey] == nil }
    #expect(
        locks(seize(10), lines(shared.filter { $0 != "shared/stuck" }) + unstarted)
            == [Lock(route: "shared/stuck", condition: nil, run: nil, state: nil)])
}

@Test func anOwnLineNeverRunNamesWhereItIsNeeded() {
    let found = locks(seize(11), lines(shared + seizedUser.filter { $0 != "seized-user/stuck" }))
    let condition = Condition(clicker: "C1", transport: "USB", route: "seized-user/stuck", env: "none")
    #expect(found == [Lock(route: "seized-user/stuck", condition: condition, run: nil, state: nil)])
}

/// Run A passes, run B starts and does not finish, then A is noted again: B is still the latest.
@Test func aLateNoteDoesNotMakeAnOldRunTheLatest() {
    let a = exitRun("shared/stuck", run: "a", at: 10)
    let late = a.filter { $0.tool != nil || $0.owner != nil }.map { note in
        Record(
            time: Date(timeIntervalSince1970: 90), row: "0", run: "a", condition: note.condition, tool: note.tool,
            owner: note.owner)
    }
    let records = lines(shared.filter { $0 != "shared/stuck" }) + a + exitRun("shared/stuck", .noEnd, run: "b", at: 20)
    #expect(locks(seize(10), records + late).map(\.run) == ["b"])
}

private func lock(
    _ route: String, _ state: ExitRunState?, clicker: String? = "C1", env: String = "none", run: String = "r1"
) -> Lock {
    Lock(
        route: route,
        condition: clicker.map { Condition(clicker: $0, transport: "USB", route: route, env: env) },
        run: state == nil ? nil : run, state: state)
}

@Test func theRefusalNamesEachLineItsRunAndTheCommand() {
    let message = lockMessage(
        [
            lock("shared/stuck", .noAnswer), lock("seized-root/time", .noEnd, run: "r2"),
            lock("shared/hangup", nil, clicker: nil),
        ], alias: "C1")
    #expect(
        message == """
            refused: these exits are not proven by their latest run
              shared/stuck      C1/USB/none  run r1: no answer yet. Did it end as it should?
                                clicker-spike note 0 --run r1 yes|no
              seized-root/time  C1/USB/none  run r2: did not log how it ended. Wait until it has ended, then:
                                sudo clicker-spike seize C1 --exit time
              shared/hangup     never run:
                                clicker-spike exits C1 --exit hangup
            """)
}

struct Remedy: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let lock: Lock
    let why: String
    let command: String
}

@Test(arguments: [
    Remedy(
        testDescription: "failed as the user", lock: lock("seized-user/stuck", .failed),
        why: "run r1: failed. Run it again; if it fails again, stop and report:",
        command: "clicker-spike seize C1 --exit stuck"),
    Remedy(
        testDescription: "a tap line, not measured, with options", lock: lock("tap/time", .notMeasured, env: "options"),
        why: "run r1: was not measured. Run it again:",
        command: "clicker-spike tap C1 --swallow --exit time --env options"),
    Remedy(
        testDescription: "never run as root", lock: lock("seized-root/control-c", nil, env: "karabiner"),
        why: "never run:", command: "sudo clicker-spike seize C1 --exit control-c --env karabiner"),
    Remedy(
        testDescription: "another clicker's shared line", lock: lock("shared/crash", .failed, clicker: "C2"),
        why: "run r1: failed. Run it again; if it fails again, stop and report:",
        command: "clicker-spike exits C2 --exit crash"),
    Remedy(
        testDescription: "a root line that only lacks the answer", lock: lock("seized-root/time", .noAnswer),
        why: "run r1: no answer yet. Did it end as it should?", command: "clicker-spike note 0 --run r1 yes|no"),
])
func eachReasonHasOneCommand(_ test: Remedy) {
    let lines = lockMessage([test.lock], alias: "C1").split(separator: "\n").map {
        $0.trimmingCharacters(in: .whitespaces)
    }
    #expect(lines.count == 3)
    #expect(lines[1].hasPrefix(test.lock.route))
    #expect(lines[1].hasSuffix(test.why))
    #expect(lines[2] == test.command)
}

/// What the message tells the owner to type is accepted by the tool.
@Test(arguments: shared + seizedUser + seizedRoot + tapped)
func theCommandsOfTheRefusalParse(route: String) throws {
    let last = lockMessage([lock(route, nil, env: "options")], alias: "C1").split(separator: "\n").last
    let words = try #require(last).split(separator: " ").map(String.init)
    #expect(words.first == (route.hasPrefix("seized-root/") ? "sudo" : "clicker-spike"))
    let arguments = Array(words.drop { $0 != "clicker-spike" }.dropFirst())
    _ = try parseArguments(arguments)
}
