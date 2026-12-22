import Foundation
import Testing

@testable import ClickerKit

struct ExitCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var fired: Exit? = .time
    var endedOtherwise = false
    var seenAtStart = true
    var stillThere = false
    let expected: Bool?
}

@Test(arguments: [
    ExitCase(testDescription: "the named exit, nothing left", expected: true),
    ExitCase(testDescription: "something left", stillThere: true, expected: false),
    ExitCase(testDescription: "another exit", fired: .stuck, expected: false),
    ExitCase(testDescription: "no exit logged", fired: nil, expected: false),
    ExitCase(testDescription: "not seen at the start", seenAtStart: false, expected: nil),
    ExitCase(testDescription: "not seen, and another exit", fired: .stuck, seenAtStart: false, expected: nil),
    ExitCase(testDescription: "ended for another reason", fired: nil, endedOtherwise: true, expected: nil),
    ExitCase(testDescription: "ended otherwise although the exit fired", endedOtherwise: true, expected: nil),
])
func theExitResult(_ test: ExitCase) {
    let result = exitResult(
        expected: .time, fired: test.fired, endedOtherwise: test.endedOtherwise, seenAtStart: test.seenAtStart,
        stillThere: test.stillThere)
    #expect(result == test.expected)
}

private func record(
    _ time: Double, tool: Bool? = nil, owner: Bool? = nil, fired: Exit? = nil, flag: String? = nil
) -> Record {
    Record(
        time: Date(timeIntervalSince1970: time), row: "0", run: "a",
        condition: Condition(clicker: "C1", transport: "USB", route: "shared/time", env: "none"), tool: tool,
        owner: owner, fired: fired, numbers: flag.map { [$0: 1] } ?? [:])
}

private let started = record(1, flag: Record.startedKey)
private let seen = record(2, flag: Record.seenAtStartKey)
private let fired = record(3, fired: .time)
private let endedOtherwise = record(3, flag: Record.endedOtherwiseKey)
private let passing = record(9, tool: true)
private let yes = record(9, owner: true)
private let no = record(9, owner: false)

struct RunCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let records: [Record]
    let expected: ExitRunState
}

@Test(arguments: [
    RunCase(testDescription: "complete", records: [started, seen, fired, passing, yes], expected: .passed),
    RunCase(
        testDescription: "the watchdog's later exit",
        records: [started, seen, fired, record(4, fired: .stuck), passing, yes], expected: .passed),
    RunCase(
        testDescription: "ended otherwise, then the watchdog fired",
        records: [started, seen, endedOtherwise, record(4, fired: .stuck), passing, yes], expected: .passed),
    RunCase(
        testDescription: "no, then yes", records: [started, seen, fired, passing, no, record(10, owner: true)],
        expected: .passed),
    RunCase(
        testDescription: "the tool says no", records: [started, seen, fired, record(9, tool: false), yes],
        expected: .failed),
    RunCase(testDescription: "the owner says no", records: [started, seen, fired, passing, no], expected: .failed),
    RunCase(testDescription: "the owner says no, no tool result", records: [started, seen, no], expected: .failed),
    RunCase(
        testDescription: "no end, but the note said false", records: [started, seen, record(9, tool: false), yes],
        expected: .failed),
    RunCase(testDescription: "only started", records: [started], expected: .noEnd),
    RunCase(testDescription: "seen, no end", records: [started, seen], expected: .noEnd),
    RunCase(testDescription: "no end, owner says yes", records: [started, seen, yes], expected: .noEnd),
    RunCase(testDescription: "never seen", records: [started, fired], expected: .notMeasured),
    RunCase(testDescription: "ended otherwise", records: [started, seen, endedOtherwise], expected: .notMeasured),
    RunCase(
        testDescription: "fired, then ended otherwise",
        records: [started, seen, fired, record(4, flag: Record.endedOtherwiseKey)], expected: .notMeasured),
    RunCase(testDescription: "no start record", records: [seen, fired, passing, yes], expected: .notMeasured),
    RunCase(testDescription: "nothing", records: [], expected: .notMeasured),
    RunCase(testDescription: "not noted", records: [started, seen, fired], expected: .noAnswer),
    RunCase(testDescription: "a tool result, no answer", records: [started, seen, fired, passing], expected: .noAnswer),
    RunCase(testDescription: "an answer, no tool result", records: [started, seen, fired, yes], expected: .noAnswer),
])
func theStateOfAnExitRun(_ test: RunCase) {
    #expect(exitRunState(test.records) == test.expected)
}
