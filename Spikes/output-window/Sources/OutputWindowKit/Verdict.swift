public enum Verdict: String, Codable, Sendable {
    case works, caveat = "works with caveat", no = "doesn't", ask = "look at the screen", notRun = "not run"
}

/// The highest median capture latency that passes row 14.
let latencyLimitMs = 50.0

/// The last of `records` in time; on a tie, the one logged later.
private func latest(_ records: [Record]) -> Record? {
    records.reduce(nil) { best, record in record.time >= best?.time ?? .distantPast ? record : best }
}

/// What the logs say about one row under one condition. Other conditions never enter it.
struct Evidence {
    /// The result record of the latest run that has one. A later run without a result does not replace it.
    let result: Record?
    /// The latest owner's note on that run.
    let owner: Record?
    /// What the table adds about the other runs of this condition.
    let remarks: [String]

    init(row: String, condition: Condition, records: [Record]) {
        let mine = records.filter { $0.row == row && $0.condition == condition }
        let measurements = mine.filter { $0.owner == nil }
        let results = measurements.filter { $0.tool != nil }
        guard let newest = latest(results) else {
            (result, owner, remarks) = (nil, nil, [])
            return
        }
        // A run should have one result; should it have more, a failed one wins.
        let failedRuns = Set(results.filter { $0.tool == false }.map(\.run))
        let chosen = results.last { $0.run == newest.run && $0.tool == false } ?? newest
        result = chosen
        owner = latest(mine.filter { $0.owner != nil && $0.run == chosen.run })

        let runs = Set(results.map(\.run))
        let failed = failedRuns.contains(chosen.run)
        let opposite = runs.filter { failedRuns.contains($0) != failed }.count
        var remarks: [String] = []
        if opposite > 0 {
            remarks.append("\(opposite) earlier \(opposite == 1 ? "run" : "runs") \(failed ? "passed" : "failed")")
        }
        if measurements.contains(where: { !runs.contains($0.run) && $0.time > chosen.time }) {
            remarks.append("a later run gave no result")
        }
        self.remarks = remarks
    }

    /// `works` needs a passing result and the owner's `yes`. Row 14 is judged by the tool alone.
    func verdict(row: String) -> Verdict {
        guard let result, let tool = result.tool else { return .notRun }
        if row == "14K" || row == "14P" {
            guard tool else { return .no }
            guard let median = result.numbers[Record.medianMsKey] else { return .notRun }
            return median <= latencyLimitMs ? .works : .no
        }
        if !tool || owner?.owner == false { return .no }
        guard let owner else { return .ask }
        return result.numbers[Record.othersAboveKey, default: 0] > 0 || !owner.note.isEmpty ? .caveat : .works
    }
}

public func verdict(row: String, condition: Condition, records: [Record]) -> Verdict {
    Evidence(row: row, condition: condition, records: records).verdict(row: row)
}

public enum NoteRefusal: Error, Equatable {
    case noRun
    case unknownRun
}

/// The record of the owner's answer on one run of a row: the latest run, unless `run` names another.
/// It takes that run's id and condition.
public func ownerNote(
    row: String, run: String?, yes: Bool, space: Space?, text: String, records: [Record]
) throws(NoteRefusal) -> Record {
    let runs = records.filter { $0.row == row && $0.owner == nil && (run == nil || $0.run == run) }
    guard let judged = latest(runs) else { throw run == nil ? .noRun : .unknownRun }
    return Record(row: row, run: judged.run, condition: judged.condition, owner: yes, space: space, note: text)
}

/// Whether the tool has a result for this row in this run. Without one the owner's answer never counts.
public func hasResult(row: String, run: String, records: [Record]) -> Bool {
    records.contains { $0.row == row && $0.run == run && $0.tool != nil }
}

/// The result record of a `safety` run, made by `note 0` in a new process [C3]. Nil if the run has one
/// already, or never made a window. `windowListed` tells whether a window id still exists.
public func exitResult(run: String, records: [Record], windowListed: (Int) -> Bool) -> Record? {
    let mine = records.filter { $0.row == "0" && $0.run == run && $0.owner == nil }
    guard !mine.contains(where: { $0.tool != nil }),
        let made = mine.last(where: { $0.numbers[Record.windowKey] != nil }),
        let id = made.numbers[Record.windowKey],
        let expected = Exit.allCases.first(where: { made.condition.name.hasSuffix("/\($0.rawValue)") })
    else { return nil }
    let fired = mine.last { $0.fired != nil }?.fired
    let listed = windowListed(Int(id))
    return Record(
        row: "0", run: run, condition: made.condition,
        tool: safetyResult(expected: expected, fired: fired, windowListed: listed),
        note: "closed by \(fired?.rawValue ?? "no known exit")\(listed ? ", window still there" : "")")
}
