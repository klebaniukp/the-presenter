import Foundation

public enum Verdict: String, Codable, Sendable {
    case works, caveat = "works with caveat", no = "doesn't", ask = "look at the screen", notRun = "not run"
}

/// Row 7: the highest 95th percentile that passes, and the fewest presses that measure it.
let p95LimitMs = 20.0
let latencyPresses = 30.0
/// Row 9: the longest time from arrival to held that passes.
let reacquireLimitMs = 2000.0

/// Row 10: how long Next has to be held once, or holding it was not tried.
let holdMs = 2000.0

/// Rows judged by the tool alone.
private let toolOnlyRows: Set = ["3", "7"]

/// The last of `records` in time; on a tie, the one logged later.
func latest(_ records: [Record]) -> Record? {
    records.reduce(nil) { best, record in record.time >= best?.time ?? .distantPast ? record : best }
}

/// When each run started: the time of its first record. Never that of a note, or of the result that
/// `note` writes, which can come long after.
func runStarts(_ records: [Record]) -> [String: Date] {
    records.reduce(into: [:]) { starts, record in
        guard record.owner == nil else { return }
        starts[record.run] = min(starts[record.run] ?? record.time, record.time)
    }
}

/// A record of the run that started last; on a tie, the one logged later.
func lastStarted(_ records: [Record], starts: [String: Date]) -> Record? {
    let start = { (record: Record) in starts[record.run] ?? .distantPast }
    return records.reduce(nil) { best, record in
        guard let best else { return record }
        return start(record) >= start(best) ? record : best
    }
}

/// When each clicker was first seen by the witness in a `listen` run, per transport and env. Until
/// then a witness count of 0 says nothing: the witness may be blind to it.
struct Controls {
    private var first: [Condition: Date] = [:]

    init(_ records: [Record]) {
        for record in records
        where record.owner == nil && record.condition.route == "shared"
            && record.numbers[Record.witnessKey, default: 0] > 0
        {
            let key = Self.key(record.condition)
            first[key] = min(first[key] ?? record.time, record.time)
        }
    }

    func exist(before record: Record) -> Bool {
        first[Self.key(record.condition)].map { $0 < record.time } ?? false
    }

    private static func key(_ condition: Condition) -> Condition {
        Condition(clicker: condition.clicker, transport: condition.transport, route: "", env: condition.env)
    }
}

/// Why a record did not measure its row, though it may have a `tool` value. Nil: nothing speaks against it.
private func whyUnmeasured(_ record: Record, _ controls: Controls) -> String? {
    if record.row == "4", record.numbers[Record.keyboardLearnedKey, default: 0] > 0 {
        return "the keyboard sent a learned key"
    }
    guard record.tool == true else { return nil }
    switch record.row {
    // A witness that saw nothing learned has to prove that it could have.
    case "4" where record.numbers[Record.witnessKey] == 0:
        if !controls.exist(before: record) { return "no earlier listen run where the witness saw the clicker" }
        return record.numbers[Record.witnessAllKey, default: 0] > 0 ? nil : "the witness saw no key in this run"
    case "6" where record.numbers[Record.pressesKey] == nil: return "no count of presses"
    case "7" where record.numbers[Record.pressesKey, default: 0] < latencyPresses: return "under 30 presses"
    case "7" where record.numbers[Record.p95MsKey] == nil: return "no percentile"
    case "9" where record.numbers[Record.reacquireMsKey] == nil: return "no time to re-seize"
    default: return nil
    }
}

/// Whether a record measured its row. A record that did not never replaces one that did.
private func isResult(_ record: Record, _ controls: Controls) -> Bool {
    record.owner == nil && record.tool != nil && whyUnmeasured(record, controls) == nil
}

/// Whether a result passes, before the owner's answer.
private func passes(_ record: Record) -> Bool {
    guard record.tool == true else { return false }
    switch record.row {
    case "4": return record.numbers[Record.witnessKey, default: 0] == 0
    case "7": return record.numbers[Record.p95MsKey, default: .infinity] <= p95LimitMs
    case "9": return record.numbers[Record.reacquireMsKey, default: .infinity] <= reacquireLimitMs
    default: return true
    }
}

/// Row 10 passed without a long press, so it says nothing about holding Next.
private func isNeverHeld(_ record: Record) -> Bool {
    record.row == "10" && passes(record) && record.numbers[Record.longestHoldMsKey, default: 0] < holdMs
}

/// What the logs say about one row under one condition. Other conditions never enter it.
struct Evidence {
    /// The result record of the run that started last among those that have one. A later run without a
    /// result does not replace it.
    let result: Record?
    /// The latest owner's note on that run.
    let owner: Record?
    /// What the table adds about the other runs of this condition.
    let remarks: [String]

    /// `mine`: the records of this row and condition. `controls` and `starts`: from all records.
    init(_ mine: [Record], controls: Controls, starts: [String: Date]) {
        let measurements = mine.filter { $0.owner == nil }
        let results = measurements.filter { isResult($0, controls) }
        let newest = lastStarted(results, starts: starts)
        // A run should have one result; should it have more, a failed one wins.
        let failedRuns = Set(results.filter { !passes($0) }.map(\.run))
        let chosen = newest.map { newest in results.last { $0.run == newest.run && !passes($0) } ?? newest }
        result = chosen
        owner = chosen.flatMap { chosen in latest(mine.filter { $0.owner != nil && $0.run == chosen.run }) }

        var remarks: [String] = []
        // Row 4 without any witness rests on the owner alone.
        if let chosen, chosen.row == "4", chosen.numbers[Record.witnessKey] == nil {
            if !chosen.note.contains("no witness") { remarks.append("no witness") }
        }
        if let chosen, isNeverHeld(chosen) { remarks.append("Next was not held for 2 s") }
        let runs = Set(results.map(\.run))
        if let chosen {
            let failed = failedRuns.contains(chosen.run)
            let opposite = runs.filter { failedRuns.contains($0) != failed }.count
            if opposite > 0 {
                remarks.append("\(opposite) earlier \(opposite == 1 ? "run" : "runs") \(failed ? "passed" : "failed")")
            }
        }
        let since = chosen.flatMap { starts[$0.run] } ?? .distantPast
        let later = measurements.filter { !runs.contains($0.run) && starts[$0.run, default: .distantPast] > since }
        if let last = lastStarted(later, starts: starts) {
            let records = later.filter { $0.run == last.run }
            let reasons = [
                records.last { !$0.note.isEmpty }?.note,
                records.compactMap { whyUnmeasured($0, controls) }.last,
            ]
            .compactMap(\.self).joined(separator: "; ")
            let what = chosen == nil ? "last run gave no result" : "a later run gave no result"
            remarks.append(reasons.isEmpty ? what : "\(what): \(reasons)")
        }
        // Row 0: the line may still show an older pass while the lock asks about a newer run.
        let started = measurements.filter { $0.row == "0" && $0.numbers[Record.startedKey] == 1 }
        if let last = lastStarted(started, starts: starts) {
            let state = exitRunState(mine.filter { $0.run == last.run })
            // A failed run whose result is the one shown needs no more words.
            if state != .passed, state != .failed || chosen?.run != last.run {
                remarks.append("\(state.reason); unlocks nothing")
            }
        }
        self.remarks = remarks
    }

    /// `works` needs a passing result and, except in rows 3 and 7, the owner's `yes`. Row 6 also needs
    /// `--pressed` to equal the count. Row 4 without a witness and row 10 without a long
    /// press are never more than a caveat.
    func verdict(row: String) -> Verdict {
        guard let result else { return .notRun }
        if !passes(result) || owner?.owner == false { return .no }
        if owner == nil, !toolOnlyRows.contains(row) { return .ask }
        if row == "6" {
            guard let pressed = owner?.numbers[Record.pressedKey] else { return .ask }
            if pressed != result.numbers[Record.pressesKey] { return .no }
        }
        let noWitness = row == "4" && result.numbers[Record.witnessKey] == nil
        let text = owner?.note ?? ""
        let hasCaveat =
            noWitness || isNeverHeld(result) || result.numbers[Record.notCapturedKey, default: 0] > 0 || !text.isEmpty
        return hasCaveat ? .caveat : .works
    }
}

public func verdict(row: String, condition: Condition, records: [Record]) -> Verdict {
    let mine = records.filter { $0.row == row && $0.condition == condition }
    return Evidence(mine, controls: Controls(records), starts: runStarts(records)).verdict(row: row)
}

public enum NoteRefusal: Error, Equatable {
    case noRun
    case unknownRun
}

/// The record of the owner's answer on one run of a row: the run that started last, unless `run` names
/// another.
/// It takes that run's id and condition.
public func ownerNote(
    row: String, run: String?, yes: Bool, pressed: Int?, text: String, records: [Record]
) throws(NoteRefusal) -> Record {
    let runs = records.filter { $0.row == row && $0.owner == nil && (run == nil || $0.run == run) }
    guard let judged = lastStarted(runs, starts: runStarts(records)) else {
        throw run == nil ? .noRun : .unknownRun
    }
    let numbers = pressed.map { [Record.pressedKey: Double($0)] } ?? [:]
    return Record(row: row, run: judged.run, condition: judged.condition, owner: yes, numbers: numbers, note: text)
}

/// Whether the tool has a result for this row in this run. Without one the owner's answer never counts.
public func hasResult(row: String, run: String, records: [Record]) -> Bool {
    let controls = Controls(records)
    return records.contains { $0.row == row && $0.run == run && isResult($0, controls) }
}
