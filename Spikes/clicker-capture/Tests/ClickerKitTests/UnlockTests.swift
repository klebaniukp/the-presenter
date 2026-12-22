import Foundation
import Testing

@testable import ClickerKit

private let shared = ["time", "control-c", "terminate", "hangup", "stuck", "crash"].map { "shared/\($0)" }
private let seizedUser = ["time", "stuck", "control-c", "hangup"].map { "seized-user/\($0)" }
private let seizedRoot = ["time", "stuck", "control-c", "hangup"].map { "seized-root/\($0)" }
private let tapped = ["tap/time", "tap/stuck"]

/// One exit run of row 0 and, unless `owner` is nil, the owner's answer.
private func line(
    _ route: String, clicker: String = "C1", transport: String = "USB", env: String = "none", tool: Bool = true,
    owner: Bool? = true, text: String = "", at time: Double = 10
) -> [Record] {
    let condition = Condition(clicker: clicker, transport: transport, route: route, env: env)
    let run = "\(condition.name) \(time)"
    let measured = Record(
        time: Date(timeIntervalSince1970: time), row: "0", run: run, condition: condition, tool: tool)
    guard let owner else { return [measured] }
    return [
        measured,
        Record(
            time: Date(timeIntervalSince1970: time + 1), row: "0", run: run, condition: condition, owner: owner,
            note: text),
    ]
}

private func lines(_ routes: [String], clicker: String = "C1", transport: String = "USB", env: String = "none")
    -> [Record]
{
    routes.flatMap { line($0, clicker: clicker, transport: transport, env: env) }
}

private func seize(_ seconds: Int, exit: Exit? = nil) -> Command {
    .seize(alias: "C1", exit: exit, RunOptions(seconds: seconds))
}

private func swallow(_ seconds: Int, exit: Exit? = nil) -> Command {
    .tap(alias: "C1", swallow: true, exit: exit, RunOptions(seconds: seconds))
}

private func unproven(_ command: Command, asRoot: Bool = false, _ records: [Record]) -> [String] {
    locked(command, asRoot: asRoot, clicker: "C1", transport: "USB", records: records)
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

struct Later: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let added: [Record]
    var lockedAgain = true
}

@Test(arguments: [
    Later(testDescription: "a later run fails", added: line("shared/stuck", tool: false, at: 30)),
    Later(testDescription: "the owner says no", added: line("shared/stuck", owner: false, at: 30)),
    Later(testDescription: "a later run is not answered", added: line("shared/stuck", owner: nil, at: 30)),
    Later(testDescription: "it fails with another clicker", added: line("shared/stuck", clicker: "C2", tool: false)),
    Later(
        testDescription: "passed with a remark", added: line("shared/stuck", text: "slow", at: 30),
        lockedAgain: false),
    Later(
        testDescription: "not answered with another clicker",
        added: line("shared/stuck", clicker: "C2", owner: nil), lockedAgain: false),
])
func aLaterFailureLocksAgain(_ test: Later) {
    #expect(unproven(seize(10), lines(shared) + test.added) == (test.lockedAgain ? ["shared/stuck"] : []))
}

@Test func aLaterFailureOfAnOwnLineLocksAgain() {
    let records = lines(shared + seizedRoot) + line("seized-root/hangup", tool: false, at: 30)
    #expect(unproven(seize(11), asRoot: true, records) == ["seized-root/hangup"])
    #expect(unproven(seize(10), asRoot: true, records).isEmpty)
}
