import Foundation
import Testing

@testable import OutputWindowKit

private let plain = Condition(name: "accessory")
private let latencyRows = ["14K", "14P"]
private let twoPartRows = resultRows.map(\.id).filter { !latencyRows.contains($0) }

private func measured(
    _ tool: Bool?, row: String = "1", at time: Double = 10, run: String = "a", condition: Condition = plain,
    numbers: [String: Double] = [:], note: String = ""
) -> Record {
    Record(
        time: Date(timeIntervalSince1970: time), row: row, run: run, condition: condition, tool: tool,
        numbers: numbers, note: note)
}

private func noted(
    _ yes: Bool, row: String = "1", at time: Double = 20, run: String = "a", condition: Condition = plain,
    space: Space? = nil, text: String = ""
) -> Record {
    Record(
        time: Date(timeIntervalSince1970: time), row: row, run: run, condition: condition, owner: yes,
        space: space, note: text)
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
    #expect(
        resultRows.map(\.id).joined(separator: " ")
            == "0 1 2 3 4 5 6 7 8K 8P 9K 9P 10K 10P 11K 11P 13K 13P 14K 14P 15K 15P 16")
}

@Test(arguments: [
    (
        "0",
        [
            "accessory/key", "accessory/mouse", "accessory/time", "accessory/control-c", "accessory/hangup",
            "accessory/stuck", "regular/key", "regular/mouse",
        ]
    ),
    ("1", ["accessory/still"]),
    ("2", ["accessory/cmdtab"]),
    ("3", ["accessory/mission"]),
    ("4", ["accessory/spaces", "accessory/fullscreen", "regular/fullscreen"]),
    ("5", ["accessory/finder"]),
    ("6", ["accessory/replug", "accessory/replug-port"]),
    ("7", ["accessory/sleep", "accessory/lid", "accessory/mirror"]),
    ("8K", ["accessory", "regular"]),
    ("9P", ["accessory", "regular"]),
    ("10K", ["accessory/order", "accessory/alpha", "accessory/fade"]),
    ("11P", ["accessory"]),
    ("13K", ["accessory/window", "accessory/cover"]),
    ("14P", ["accessory/window", "accessory/cover"]),
    ("15K", ["accessory/window", "accessory/cover"]),
    ("16", [""]),
])
func anEmptyTableShowsTheConditionsOfTheSpec(row: String, conditions: [String]) {
    #expect(lines(of: row, []).map { $0[1] } == conditions)
}

@Test func everyLineOfAnEmptyLogIsNotRun() {
    let table = resultsTable([]).split(separator: "\n")
    #expect(table.count == 49 + 2)
    #expect(table.dropFirst(2).allSatisfy { $0.hasSuffix("| not run |  |  |") })
    for row in resultRows {
        for name in row.conditions {
            #expect(verdict(row: row.id, condition: Condition(name: name), records: []) == .notRun)
        }
    }
}

struct Answers: Sendable, CustomTestStringConvertible {
    let tool: Bool?
    let owner: Bool?
    let expected: Verdict
    var testDescription: String { "tool \(String(describing: tool)), owner \(String(describing: owner))" }
}

@Test(
    arguments: twoPartRows,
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
    var records = [measured(answers.tool, row: row)]
    if let owner = answers.owner { records.append(noted(owner, row: row)) }
    #expect(verdict(row: row, condition: plain, records: records) == answers.expected)
}

struct Latency: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var tool: Bool? = true
    var median: Double?
    var owner: Bool?
    let expected: Verdict
}

@Test(
    arguments: latencyRows,
    [
        Latency(testDescription: "fast", median: 33, expected: .works),
        Latency(testDescription: "at the limit", median: 50, expected: .works),
        Latency(testDescription: "over the limit", median: 50.1, expected: .no),
        Latency(testDescription: "failed", tool: false, median: 33, expected: .no),
        Latency(testDescription: "not measured", tool: nil, median: 33, expected: .notRun),
        Latency(testDescription: "no median", expected: .notRun),
        Latency(testDescription: "owner is not asked", median: 33, owner: false, expected: .works),
    ])
func latencyRow(row: String, test: Latency) {
    let numbers = test.median.map { [Record.medianMsKey: $0] } ?? [:]
    var records = [measured(test.tool, row: row, numbers: numbers)]
    if let owner = test.owner { records.append(noted(owner, row: row)) }
    #expect(verdict(row: row, condition: plain, records: records) == test.expected)
}

struct History: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let records: [Record]
    let expected: Verdict
    var note = ""
}

@Test(arguments: [
    History(testDescription: "owner only", records: [noted(true)], expected: .notRun),
    History(testDescription: "only unmeasured runs", records: [measured(nil), noted(true)], expected: .notRun),
    History(
        testDescription: "note on another run", records: [measured(true), noted(true, run: "b")], expected: .ask),
    History(
        testDescription: "note on the older run",
        records: [measured(true), noted(true), measured(true, at: 30, run: "b")], expected: .ask),
    History(
        testDescription: "note logged before its result", records: [noted(true, at: 5), measured(true)],
        expected: .works),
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
        testDescription: "steps of the same run", records: [measured(nil), measured(true), measured(nil, at: 11)],
        expected: .ask),
    History(
        testDescription: "a second, failed result in one run",
        records: [measured(false), measured(true, at: 11), noted(true)], expected: .no),
    History(
        testDescription: "others above", records: [measured(true, numbers: [Record.othersAboveKey: 1]), noted(true)],
        expected: .caveat),
    History(
        testDescription: "others above in a step only",
        records: [measured(nil, numbers: [Record.othersAboveKey: 1]), measured(true), noted(true)], expected: .works),
    History(
        testDescription: "yes with text", records: [measured(true), noted(true, text: "a thin line")],
        expected: .caveat, note: "a thin line"),
    History(
        testDescription: "a tool note is no caveat", records: [measured(true, note: "level 1000"), noted(true)],
        expected: .works, note: "level 1000"),
    History(
        testDescription: "another row", records: [measured(true, row: "2"), noted(true, row: "2")], expected: .notRun),
])
func history(_ test: History) {
    #expect(verdict(row: "1", condition: plain, records: test.records) == test.expected)
    let line = lines(of: "1", test.records).first { $0[1] == "accessory" }
    #expect(line?[5] ?? "" == test.note)
}

struct Conditions: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let row: String
    let records: [Record]
    let expected: [String]
}

private let order = Condition(name: "accessory/order", level: 1000)
private let fade = Condition(name: "accessory/fade", level: 1000)
private let regular = Condition(name: "regular")

@Test(arguments: [
    Conditions(
        testDescription: "accessory passes, then regular fails", row: "9K",
        records: [
            measured(true, row: "9K"), noted(true, row: "9K"),
            measured(false, row: "9K", at: 30, run: "b", condition: regular),
        ],
        expected: ["accessory: works: ", "regular: doesn't: "]),
    Conditions(
        testDescription: "order passes, then fade fails", row: "10K",
        records: [
            measured(true, row: "10K", condition: order), noted(true, row: "10K", condition: order),
            measured(false, row: "10K", at: 30, run: "b", condition: fade),
        ],
        expected: ["accessory/order @1000: works: ", "accessory/alpha: not run: ", "accessory/fade @1000: doesn't: "]),
    Conditions(
        testDescription: "one condition at two levels", row: "11K",
        records: [
            measured(true, row: "11K", condition: Condition(name: "accessory", level: 1000)),
            measured(false, row: "11K", at: 30, run: "b", condition: Condition(name: "accessory", level: 101)),
        ],
        expected: ["accessory @101: doesn't: ", "accessory @1000: look at the screen: "]),
    Conditions(
        testDescription: "a level replaces only its own placeholder", row: "13P",
        records: [measured(true, row: "13P", condition: Condition(name: "accessory/cover", level: 1000))],
        expected: ["accessory/window: not run: ", "accessory/cover @1000: look at the screen: "]),
    Conditions(
        testDescription: "the full ladder stays", row: "9P",
        records: [measured(true, row: "9P", condition: Condition(name: "accessory", level: 1000))],
        expected: ["accessory: not run: ", "accessory @1000: look at the screen: ", "regular: not run: "]),
    Conditions(
        testDescription: "another condition appears when measured", row: "11P",
        records: [measured(nil, row: "11P", condition: regular)],
        expected: ["accessory: not run: ", "regular: not run: "]),
])
func oneLinePerCondition(_ test: Conditions) {
    #expect(summary(of: test.row, test.records) == test.expected)
}

@Test func numbersComeFromTheResultRecordOnly() {
    let records = [
        measured(false, row: "9K", numbers: ["level": 25, "old": 1], note: "old"),
        measured(nil, row: "9K", at: 11, run: "b", numbers: ["step": 1]),
        measured(true, row: "9K", at: 12, run: "b", numbers: ["level": 2_147_483_628, "ms": 16.66], note: "new"),
        measured(nil, row: "9K", at: 13, run: "b", numbers: ["sample": 1]),
    ]
    let line = lines(of: "9K", records)[0]
    #expect(line[4] == "level=2147483628, ms=16.7")
    #expect(line[5] == "new; 1 earlier run failed")
}

struct NoteCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var row = "10K"
    var run: String?
    let records: [Record]
    /// Nil: refused.
    var judged: String?
    var condition: Condition?
    var refusal: NoteRefusal?
}

private let twoRuns = [
    measured(true, row: "10K", run: "a", condition: order),
    measured(nil, row: "10K", at: 30, run: "b", condition: fade),
]

@Test(arguments: [
    NoteCase(testDescription: "the latest run", records: twoRuns, judged: "b", condition: fade),
    NoteCase(testDescription: "a named run", run: "a", records: twoRuns, judged: "a", condition: order),
    NoteCase(testDescription: "no run", records: [], refusal: .noRun),
    NoteCase(testDescription: "only another row has a run", row: "10P", records: twoRuns, refusal: .noRun),
    NoteCase(testDescription: "only notes", records: [noted(true, row: "10K")], refusal: .noRun),
    NoteCase(testDescription: "unknown run", run: "c", records: twoRuns, refusal: .unknownRun),
])
func aNoteBelongsToOneRun(_ test: NoteCase) {
    let result = Result { () throws(NoteRefusal) -> Record in
        try ownerNote(row: test.row, run: test.run, yes: true, space: nil, text: "seen", records: test.records)
    }
    switch result {
    case .success(let record):
        #expect(record.run == test.judged)
        #expect(record.condition == test.condition)
        #expect(record.owner == true && record.tool == nil && record.note == "seen")
    case .failure(let refusal):
        #expect(refusal == test.refusal)
    }
}

@Test(arguments: [Space.own, .shared, .unsure])
func theSpaceIsShownAndNeverACaveat(space: Space) {
    let records = [measured(true, row: "8K"), noted(true, row: "8K", space: space)]
    #expect(summary(of: "8K", records)[0] == "accessory: works: Space: \(space.rawValue)")
}

@Test(arguments: ["10K", "10P", "11K", "11P"])
func flickerRowsSayTheyNeedTheVideo(row: String) {
    #expect(lines(of: row, []).allSatisfy { $0[2].contains("owner's video") })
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
