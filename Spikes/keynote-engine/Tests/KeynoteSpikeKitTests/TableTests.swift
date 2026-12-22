import EngineKit
import Foundation
import Testing

@testable import KeynoteSpikeKit

private func record(_ command: String, _ verdict: Verdict?, row: String = "4", note: String? = nil) -> LogRecord {
    LogRecord(command: command, row: row, verdict: verdict, details: note.map { ["note": $0] } ?? [:])
}

private func row4(_ records: [LogRecord]) -> ResultRow {
    resultRows(from: records).first { $0.id == "4" }!
}

@Test func tableWithoutRunsHasEveryRowNotRun() {
    let rows = resultRows(from: [])
    #expect(rows.map(\.id) == (0...13).map(String.init))
    #expect(rows.allSatisfy { $0.verdict == .notRun && $0.numbers.isEmpty && $0.note.isEmpty })
}

@Test("One verdict from the latest of each command", arguments: [
    ([("next", Verdict.no), ("next", .works)], Verdict.works),
    ([("next", .works), ("previous", .no)], .caveat),
    ([("next", .works), ("previous", .ask)], .ask),
    ([("next", .no), ("previous", .ask)], .ask),
    ([("next", .works), ("previous", .caveat)], .caveat),
])
func overallVerdict(latest: [(String, Verdict)], expected: Verdict) {
    #expect(row4(latest.map { record($0.0, $0.1) }).verdict == expected)
}

@Test func numbersAreCollectedOverRunsAndNotesAreTheLatest() {
    let timed = { (milliseconds: Int) in
        LogRecord(command: "show next", row: "4", reply: .milliseconds(milliseconds), effectLag: .milliseconds(50))
    }
    let row = row4([
        timed(10), timed(30), record("show next", .ask, note: "old"), record("show next", .ask, note: "new"),
        LogRecord(command: "show next", row: "4", reply: .seconds(2), failure: AEFailure(code: -1712)),
    ])
    #expect(row.numbers.contains("show next: reply n=2, min 10.0 / median 20.0"))
    #expect(row.numbers.contains("1 failed"))
    #expect(row.numbers.contains("effect n=2, min 50.0"))
    #expect(row.note == "show next: new")
}

private let noteCases: [([(Verdict?, String?)], Verdict, String)] = [
    ([(.works, "old"), (nil, "says nothing")], .works, "next: old"),
    ([(.works, "old"), (.ask, nil)], .ask, ""),
    ([(nil, "says nothing")], .notRun, "next: says nothing"),
]

@Test("Verdict and note come from the same record", arguments: noteCases)
func verdictAndNoteFromOneRecord(runs: [(Verdict?, String?)], verdict: Verdict, note: String) {
    let row = row4(runs.map { record("next", $0.0, note: $0.1) })
    #expect(row.verdict == verdict)
    #expect(row.note == note)
}

@Test func aCommandThatJudgedNothingAddsNoNoteBesideAVerdict() {
    let row = row4([record("next", .works, note: "moved"), record("previous", nil, note: "says nothing")])
    #expect(row.verdict == .works)
    #expect(row.note == "next: moved")
}

@Test func tableSubcommandPrintsFromTheLogAndSendsNothing() {
    let keynote = FakeKeynote()
    keynote.records = [record("show next", .works)]
    #expect(keynote.run("table") == ExitCode.done)
    #expect(keynote.text.contains("| 4 | Next / previous, one build at a time; bursts | works |"))
    #expect(keynote.sender.sent.isEmpty)
}

@Test func findingsHasTheSameRowsAndTheRequiredHeadings() throws {
    let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    let findings = try String(contentsOf: package.appending(path: "FINDINGS.md"), encoding: .utf8)
    for row in resultRows(from: []) {
        #expect(findings.contains("\n| \(row.id) | \(row.capability) |"))
    }
    for heading in ["Dictionary", "Setup", "Results", "Decision", "Impact on the plan"] {
        #expect(findings.contains("\n## \(heading)\n"))
    }
}
