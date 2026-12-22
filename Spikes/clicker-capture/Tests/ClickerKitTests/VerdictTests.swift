import Foundation
import Testing

@testable import ClickerKit

private func condition(
    _ route: String = "root", clicker: String = "C1", transport: String = "USB", env: String = "none"
) -> Condition {
    Condition(clicker: clicker, transport: transport, route: route, env: env)
}

private func measured(
    _ tool: Bool?, row: String = "5", at time: Double = 10, run: String = "a", condition: Condition = condition(),
    numbers: [String: Double] = [:], note: String = ""
) -> Record {
    Record(
        time: Date(timeIntervalSince1970: time), row: row, run: run, condition: condition, tool: tool,
        numbers: numbers, note: note)
}

private func noted(
    _ yes: Bool, row: String = "5", at time: Double = 20, run: String = "a", condition: Condition = condition(),
    pressed: Int? = nil, text: String = ""
) -> Record {
    Record(
        time: Date(timeIntervalSince1970: time), row: row, run: run, condition: condition, owner: yes,
        numbers: pressed.map { [Record.pressedKey: Double($0)] } ?? [:], note: text)
}

/// The cells of the table's lines for one row: id, condition, capability, verdict, numbers, note.
private func lines(of row: String, _ records: [Record]) -> [[String]] {
    resultsTable(records).split(separator: "\n").map(String.init)
        .filter { $0.hasPrefix("| \(row) |") }
        .map { $0.dropFirst(2).dropLast(2).components(separatedBy: " | ") }
}

/// Condition, verdict and note of each line of one row.
private func summary(of row: String, _ records: [Record]) -> [String] {
    lines(of: row, records).map { "\($0[1]): \($0[3]): \($0[5])" }
}

@Test func theRowsAreThoseOfTheSpec() {
    #expect(resultRows.map(\.id).joined(separator: " ") == "0 1 2 3 4 5 6 7 8 9 10 11")
}

@Test(arguments: [
    (
        "0",
        [
            "shared/time", "shared/control-c", "shared/terminate", "shared/hangup", "shared/stuck", "shared/crash",
            "seized-user/time", "seized-user/stuck", "seized-user/control-c", "seized-user/hangup",
            "seized-root/time", "seized-root/stuck", "seized-root/control-c", "seized-root/hangup",
            "tap/time", "tap/stuck",
        ]
    ),
    ("1", ["shared"]), ("2", ["shared"]), ("3", ["user", "root"]), ("4", ["user", "root"]),
    ("5", ["user", "root"]), ("6", ["user", "root"]), ("7", ["shared", "user", "root"]), ("8", ["shared"]),
    ("9", ["user", "root"]), ("10", ["tap"]), ("11", ["mapping"]),
])
func anEmptyTableShowsTheConditionsOfTheSpec(row: String, conditions: [String]) {
    #expect(lines(of: row, []).map { $0[1] } == conditions)
}

@Test func everyLineOfAnEmptyLogIsNotRun() {
    let table = resultsTable([]).split(separator: "\n")
    #expect(table.count == 34 + 2)
    #expect(table.dropFirst(2).allSatisfy { $0.hasSuffix("| not run |  |  |") })
    #expect(resultRows.flatMap { lines(of: $0.id, []) }.allSatisfy { !$0[1].isEmpty })
}

struct Answers: Sendable, CustomTestStringConvertible {
    let tool: Bool?
    let owner: Bool?
    let expected: Verdict
    var testDescription: String { "tool \(String(describing: tool)), owner \(String(describing: owner))" }
}

@Test(
    arguments: ["0", "1", "2", "5", "8", "10", "11"],
    [
        Answers(tool: true, owner: true, expected: .works),
        Answers(tool: true, owner: false, expected: .no),
        Answers(tool: true, owner: nil, expected: .ask),
        Answers(tool: false, owner: true, expected: .no),
        Answers(tool: false, owner: nil, expected: .no),
        Answers(tool: nil, owner: true, expected: .notRun),
        Answers(tool: nil, owner: false, expected: .notRun),
    ])
func twoPartRow(row: String, answers: Answers) {
    // Without a long press, row 10 has a caveat of its own.
    var records = [measured(answers.tool, row: row, numbers: row == "10" ? [Record.longestHoldMsKey: 2000] : [:])]
    if let owner = answers.owner { records.append(noted(owner, row: row)) }
    #expect(verdict(row: row, condition: condition(), records: records) == answers.expected)
}

struct RowCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let row: String
    var tool: Bool? = true
    var numbers: [String: Double] = [:]
    var owner: Bool?
    var pressed: Int?
    var text = ""
    let expected: Verdict
}

private func timing(_ p95: Double, _ presses: Double) -> [String: Double] {
    [Record.p95MsKey: p95, Record.pressesKey: presses]
}

@Test(arguments: [
    RowCase(testDescription: "seize needs no owner", row: "3", expected: .works),
    RowCase(testDescription: "seize failed", row: "3", tool: false, expected: .no),
    RowCase(
        testDescription: "seize left an interface", row: "3", numbers: [Record.notCapturedKey: 1], expected: .caveat),
    RowCase(testDescription: "nothing left out", row: "3", numbers: [Record.notCapturedKey: 0], expected: .works),
    RowCase(testDescription: "the owner says no to a seize", row: "3", owner: false, expected: .no),
    RowCase(testDescription: "fast", row: "7", numbers: timing(4, 30), expected: .works),
    RowCase(testDescription: "at the limit", row: "7", numbers: timing(20, 30), expected: .works),
    RowCase(testDescription: "over the limit", row: "7", numbers: timing(20.1, 30), expected: .no),
    RowCase(testDescription: "too few presses", row: "7", numbers: timing(4, 29), expected: .notRun),
    RowCase(testDescription: "no percentile", row: "7", numbers: [Record.pressesKey: 40], expected: .notRun),
    RowCase(testDescription: "never came back", row: "9", tool: nil, owner: true, expected: .notRun),
    RowCase(testDescription: "came back, not re-seized", row: "9", tool: false, expected: .no),
    RowCase(
        testDescription: "quick reconnect", row: "9",
        numbers: [Record.reacquireMsKey: 2000], owner: true, expected: .works),
    RowCase(
        testDescription: "slow reconnect", row: "9",
        numbers: [Record.reacquireMsKey: 2001], owner: true, expected: .no),
    RowCase(testDescription: "no reconnect time", row: "9", owner: true, expected: .notRun),
    RowCase(
        testDescription: "count agrees", row: "6",
        numbers: [Record.pressesKey: 40], owner: true, pressed: 40, expected: .works),
    RowCase(
        testDescription: "a press lost", row: "6",
        numbers: [Record.pressesKey: 39], owner: true, pressed: 40, expected: .no),
    RowCase(
        testDescription: "a press too many", row: "6",
        numbers: [Record.pressesKey: 41], owner: true, pressed: 40, expected: .no),
    RowCase(testDescription: "no --pressed", row: "6", numbers: [Record.pressesKey: 40], owner: true, expected: .ask),
    RowCase(testDescription: "not answered", row: "6", numbers: [Record.pressesKey: 40], expected: .ask),
    RowCase(
        testDescription: "Next held", row: "10", numbers: [Record.longestHoldMsKey: 2000], owner: true,
        expected: .works),
    RowCase(
        testDescription: "Next held too briefly", row: "10", numbers: [Record.longestHoldMsKey: 1999], owner: true,
        expected: .caveat),
    RowCase(testDescription: "Next never held", row: "10", owner: true, expected: .caveat),
    RowCase(testDescription: "nothing counted", row: "6", owner: true, pressed: 0, expected: .notRun),
    RowCase(
        testDescription: "uncaptured interfaces", row: "4", numbers: [Record.notCapturedKey: 2], owner: true,
        expected: .caveat),
    RowCase(testDescription: "no witness at all is at most a caveat", row: "4", owner: true, expected: .caveat),
    RowCase(testDescription: "no witness, the owner says no", row: "4", owner: false, expected: .no),
    RowCase(testDescription: "no witness, no answer", row: "4", expected: .ask),
    RowCase(
        testDescription: "the witness saw keys", row: "4", numbers: [Record.witnessKey: 2], owner: true,
        expected: .no),
    RowCase(
        testDescription: "the keyboard sent a learned key, the witness saw it", row: "4", tool: false,
        numbers: [Record.witnessKey: 2, Record.keyboardLearnedKey: 1], owner: true, expected: .notRun),
    RowCase(
        testDescription: "the keyboard sent a learned key, no witness", row: "4",
        numbers: [Record.keyboardLearnedKey: 1], owner: true, expected: .notRun),
])
func rowRules(_ test: RowCase) {
    var records = [measured(test.tool, row: test.row, numbers: test.numbers)]
    if let owner = test.owner {
        records.append(noted(owner, row: test.row, pressed: test.pressed, text: test.text))
    }
    #expect(verdict(row: test.row, condition: condition(), records: records) == test.expected)
}

@Test func aRowTenWithoutAHoldSaysSo() {
    let records = { (hold: Double, tool: Bool) in
        [measured(tool, row: "10", condition: condition("tap"), numbers: [Record.longestHoldMsKey: hold])]
    }
    #expect(summary(of: "10", records(500, true))[0].hasSuffix(": Next was not held for 2 s"))
    #expect(!summary(of: "10", records(2000, true))[0].contains("held"))
    #expect(!summary(of: "10", records(500, false))[0].contains("held"))
}

private func silentWitness(at time: Double = 10, run: String = "a", all: Double? = 8) -> Record {
    var numbers = [Record.witnessKey: 0.0]
    numbers[Record.witnessAllKey] = all
    return measured(true, row: "4", at: time, run: run, numbers: numbers)
}

/// A `listen` run whose witness saw `count` events.
private func listen(_ count: Double, at time: Double = 5, condition: Condition = condition("shared")) -> Record {
    measured(nil, row: "7", at: time, run: "l", condition: condition, numbers: [Record.witnessKey: count])
}

private let noControl = "last run gave no result: no earlier listen run where the witness saw the clicker"

struct ControlCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var control: [Record] = [listen(3)]
    var witnessAll: Double? = 8
    let expected: Verdict
    var note = noControl
}

private let blind = "last run gave no result: the witness saw no key in this run"

@Test(arguments: [
    ControlCase(testDescription: "both hold", expected: .works, note: ""),
    ControlCase(testDescription: "no control run", control: [], expected: .notRun),
    ControlCase(testDescription: "control run saw nothing", control: [listen(0)], expected: .notRun),
    ControlCase(testDescription: "control run came later", control: [listen(3, at: 30)], expected: .notRun),
    ControlCase(
        testDescription: "another clicker", control: [listen(3, condition: condition("shared", clicker: "C2"))],
        expected: .notRun),
    ControlCase(
        testDescription: "another transport",
        control: [listen(3, condition: condition("shared", transport: "Bluetooth"))], expected: .notRun),
    ControlCase(
        testDescription: "another env", control: [listen(3, condition: condition("shared", env: "options"))],
        expected: .notRun),
    ControlCase(
        testDescription: "not a listen run", control: [listen(3, condition: condition("mapping"))], expected: .notRun),
    ControlCase(testDescription: "blind in this process", witnessAll: 0, expected: .notRun, note: blind),
    ControlCase(testDescription: "no count of all keys", witnessAll: nil, expected: .notRun, note: blind),
])
func aSilentWitnessHasToProveItself(_ test: ControlCase) {
    let records = test.control + [silentWitness(all: test.witnessAll), noted(true, row: "4")]
    #expect(verdict(row: "4", condition: condition(), records: records) == test.expected)
    #expect(hasResult(row: "4", run: "a", records: records) == (test.expected == .works))
    #expect(lines(of: "4", records).first { $0[1] == "C1/USB/root/none" }?[5] == test.note)
}

@Test(arguments: [0, nil])
func aBlindRunDoesNotHideAnOlderResult(witnessAll: Double?) {
    let records = [
        listen(3), silentWitness(), noted(true, row: "4"), silentWitness(at: 30, run: "b", all: witnessAll),
    ]
    #expect(
        lines(of: "4", records).first { $0[1] == "C1/USB/root/none" }.map { [$0[3], $0[5]] }
            == ["works", "a later run gave no result: the witness saw no key in this run"])
}

@Test func aRunWithoutAnyWitnessSaysSo() {
    let records = [measured(true, row: "4"), noted(true, row: "4")]
    #expect(
        lines(of: "4", records).first { $0[1] == "C1/USB/root/none" }.map { [$0[3], $0[5]] }
            == ["works with caveat", "no witness"])
    let own = [measured(true, row: "4", note: "no witness: media keys"), noted(true, row: "4")]
    #expect(lines(of: "4", own).first { $0[1] == "C1/USB/root/none" }?[5] == "no witness: media keys")
}

struct Unmeasured: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let records: [Record]
    let note: String
}

@Test(arguments: [
    Unmeasured(
        testDescription: "the run's note", records: [measured(nil, note: "heldByOther")],
        note: "last run gave no result: heldByOther"),
    Unmeasured(
        testDescription: "only the latest run",
        records: [measured(nil, note: "old"), measured(nil, at: 30, run: "b", note: "heldByOther")],
        note: "last run gave no result: heldByOther"),
    Unmeasured(
        testDescription: "the last note of the run",
        records: [measured(nil, note: "heldByOther"), measured(nil, at: 11)],
        note: "last run gave no result: heldByOther"),
    Unmeasured(testDescription: "no note", records: [measured(nil)], note: "last run gave no result"),
])
func aLineWithOnlyUnmeasuredRunsShowsWhy(_ test: Unmeasured) {
    let line = lines(of: "5", test.records).first { $0[1] == "C1/USB/root/none" }
    #expect(line.map { [$0[3], $0[5]] } == ["not run", test.note])
}

@Test func aRunWithoutControlDoesNotHideAnOlderResult() {
    let records = [
        measured(false, row: "4", numbers: [Record.witnessKey: 2]),
        silentWitness(at: 30, run: "b"),
    ]
    let why = "no earlier listen run where the witness saw the clicker"
    #expect(summary(of: "4", records).last == "C1/USB/root/none: doesn't: a later run gave no result: \(why)")
}

struct History: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let records: [Record]
    let expected: Verdict
    var note = ""
}

@Test(arguments: [
    History(testDescription: "owner only", records: [noted(true)], expected: .notRun),
    History(
        testDescription: "only unmeasured runs", records: [measured(nil), noted(true)], expected: .notRun,
        note: "last run gave no result"),
    History(
        testDescription: "note on another run", records: [measured(true), noted(true, run: "b")], expected: .ask),
    History(
        testDescription: "note on the older run",
        records: [measured(true), noted(true), measured(true, at: 30, run: "b")], expected: .ask),
    History(
        testDescription: "latest note counts", records: [measured(true), noted(false), noted(true, at: 30)],
        expected: .works),
    History(
        testDescription: "pass, then an unmeasured run",
        records: [measured(true), noted(true), measured(nil, at: 30, run: "b"), noted(false, at: 40, run: "b")],
        expected: .works, note: "a later run gave no result"),
    History(
        testDescription: "fail, then pass",
        records: [measured(false), measured(true, at: 11, run: "b"), noted(true, run: "b")],
        expected: .works, note: "1 earlier run failed"),
    History(
        testDescription: "two passes, then fail",
        records: [measured(true), measured(true, at: 11, run: "b"), measured(false, at: 12, run: "c")],
        expected: .no, note: "2 earlier runs passed"),
    History(
        testDescription: "a second, failed result in one run",
        records: [measured(false), measured(true, at: 11), noted(true)], expected: .no),
    History(
        testDescription: "a tool note is no caveat", records: [measured(true, note: "no witness"), noted(true)],
        expected: .works, note: "no witness"),
    History(
        testDescription: "another row", records: [measured(true, row: "8"), noted(true, row: "8")], expected: .notRun),
])
func history(_ test: History) {
    #expect(verdict(row: "5", condition: condition(), records: test.records) == test.expected)
    let line = lines(of: "5", test.records).first { $0[1] == "C1/USB/root/none" }
    #expect(line?[5] ?? "" == test.note)
}

@Test func userFailingAndRootPassingAreTwoLines() {
    let records = [
        measured(false, row: "3", condition: condition("user"), note: "not privileged"),
        measured(true, row: "3", at: 30, run: "b"),
    ]
    #expect(
        summary(of: "3", records) == ["C1/USB/user/none: doesn't: not privileged", "C1/USB/root/none: works: "])
}

@Test func aLaterRunUnderAnotherConditionHidesNothing() {
    let records = [
        measured(true), noted(true),
        measured(false, at: 30, run: "b", condition: condition(env: "options")),
        measured(true, at: 40, run: "c", condition: condition(clicker: "C2", transport: "Bluetooth")),
    ]
    #expect(
        summary(of: "5", records) == [
            "C1/USB/user/none: not run: ", "C1/USB/root/none: works: ",
            "C1/USB/user/options: not run: ", "C1/USB/root/options: doesn't: ",
            "C2/Bluetooth/user/none: not run: ", "C2/Bluetooth/root/none: look at the screen: ",
        ])
}

@Test func eachMeasuredClickerShowsItsMissingExits() {
    let proven = condition("shared/time")
    let records = [measured(true, row: "0", condition: proven), noted(true, row: "0", condition: proven)]
    let found = summary(of: "0", records)
    #expect(found.count == 16)
    #expect(found[0] == "C1/USB/shared/time/none: works: ")
    #expect(found[1] == "C1/USB/shared/control-c/none: not run: ")
    #expect(found[15] == "C1/USB/tap/stuck/none: not run: ")
}

@Test func numbersComeFromTheResultAndTheOwnersCount() {
    let heard = condition("shared")
    let records = [
        measured(false, row: "8", condition: heard, numbers: ["old": 1], note: "old"),
        measured(
            true, row: "8", at: 12, run: "b", condition: heard, numbers: [Record.pressesKey: 3, "gapMs": 16.66],
            note: "woke"),
        measured(nil, row: "8", at: 13, run: "b", condition: heard, numbers: ["sample": 1]),
        noted(true, row: "8", run: "b", condition: heard, pressed: 5),
    ]
    let line = lines(of: "8", records)[0]
    #expect(line[4] == "gapMs=16.7, presses=3, pressed=5, lost=2")
    #expect(line[5] == "woke; 1 earlier run failed")
}

struct NoteCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var row = "5"
    var run: String?
    let records: [Record]
    /// Nil: refused.
    var judged: String?
    var judgedCondition: Condition?
    var refusal: NoteRefusal?
}

private let twoRuns = [
    measured(true, run: "a"), measured(nil, at: 30, run: "b", condition: condition("user")),
]

@Test(arguments: [
    NoteCase(testDescription: "the latest run", records: twoRuns, judged: "b", judgedCondition: condition("user")),
    NoteCase(testDescription: "a named run", run: "a", records: twoRuns, judged: "a", judgedCondition: condition()),
    NoteCase(testDescription: "no run", records: [], refusal: .noRun),
    NoteCase(testDescription: "only another row has a run", row: "6", records: twoRuns, refusal: .noRun),
    NoteCase(testDescription: "only notes", records: [noted(true)], refusal: .noRun),
    NoteCase(testDescription: "unknown run", run: "c", records: twoRuns, refusal: .unknownRun),
])
func aNoteBelongsToOneRun(_ test: NoteCase) {
    let result = Result { () throws(NoteRefusal) -> Record in
        try ownerNote(row: test.row, run: test.run, yes: true, pressed: 4, text: "seen", records: test.records)
    }
    switch result {
    case .success(let record):
        #expect(record.run == test.judged)
        #expect(record.condition == test.judgedCondition)
        #expect(record.owner == true && record.tool == nil && record.note == "seen")
        #expect(record.numbers == [Record.pressedKey: 4])
    case .failure(let refusal):
        #expect(refusal == test.refusal)
    }
}

@Test(arguments: [
    ("a | b", "a \\| b"),
    ("a\\|b", "a\\\\\\|b"),
    ("two\nlines", "two lines"),
])
func tableEscapesNotes(note: String, expected: String) {
    let table = resultsTable([measured(true), noted(true, text: note)])
    #expect(table.contains("| works with caveat |  | \(expected) |"))
}

private let exitLine = Condition(clicker: "C1", transport: "USB", route: "shared/time", env: "none")

/// Run `a` passed and was noted; run `b` started after it; then `a` is noted again, later than `b`.
private func notedLate(_ b: ExitRunState) -> [Record] {
    let again = [
        measured(true, row: "0", at: 90, run: "a", condition: exitLine),
        noted(true, row: "0", at: 90, run: "a", condition: exitLine),
    ]
    return exitRun("shared/time", run: "a", at: 10) + exitRun("shared/time", b, run: "b", at: 20) + again
}

private func exitCells(_ records: [Record]) -> [String]? {
    lines(of: "0", records).first { $0[1] == "C1/USB/shared/time/none" }.map { [$0[3], $0[5]] }
}

@Test func theLatestRunIsTheOneThatStartedLast() {
    #expect(exitCells(notedLate(.failed)) == ["doesn't", "1 earlier run passed"])
    #expect(verdict(row: "0", condition: exitLine, records: notedLate(.failed)) == .no)
}

@Test(arguments: [ExitRunState.noEnd, .notMeasured, .noAnswer, .failed, .passed])
func aNoteWithoutARunGoesToTheRunThatStartedLast(state: ExitRunState) throws {
    let record = try ownerNote(row: "0", run: nil, yes: true, pressed: nil, text: "", records: notedLate(state))
    #expect(record.run == "b")
}

@Test(arguments: [
    (ExitRunState.noEnd, "did not log how it ended"), (.notMeasured, "was not measured"),
    (.noAnswer, "no answer yet"),
])
func anOlderPassStaysButUnlocksNothing(state: ExitRunState, reason: String) {
    #expect(exitCells(notedLate(state)) == ["works", "a later run gave no result; \(reason); unlocks nothing"])
    let only = exitRun("shared/time", state)
    #expect(exitCells(only) == ["not run", "last run gave no result; \(reason); unlocks nothing"])
}

@Test func aPassedOrShownFailedRunAddsNoWarning() {
    #expect(exitCells(exitRun("shared/time")) == ["works", ""])
    #expect(exitCells(exitRun("shared/time", .failed)) == ["doesn't", ""])
}

/// The owner answered "no" to a run without a tool result: the older pass is shown, and said to be void.
@Test func aFailedRunWithoutAResultIsNamed() {
    let records =
        exitRun("shared/time", run: "a", at: 10) + exitRun("shared/time", .noAnswer, run: "b", at: 20)
        + [noted(false, row: "0", at: 21, run: "b", condition: exitLine)]
    #expect(exitCells(records) == ["works", "a later run gave no result; failed; unlocks nothing"])
}
