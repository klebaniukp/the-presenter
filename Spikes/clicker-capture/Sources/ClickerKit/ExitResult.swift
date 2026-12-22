/// The tool's result for one exit (row 0), from what the run logged and what a new process found.
/// Nil: not measured.
///
/// `seenAtStart`: our client or tap was found when the run began; otherwise "gone" proves nothing.
/// `endedOtherwise`: the run ended for a reason that is no exit, such as a lost keyboard.
/// `stillThere`: the process, or a client or tap of it, is left.
public func exitResult(
    expected: Exit, fired: Exit?, endedOtherwise: Bool, seenAtStart: Bool, stillThere: Bool
) -> Bool? {
    guard seenAtStart, !endedOtherwise else { return nil }
    return fired == expected && !stillThere
}

/// Where one exit run stands. Only `passed` unlocks anything.
public enum ExitRunState: Equatable, Sendable {
    case failed, noEnd, notMeasured, noAnswer, passed

    /// Why a run in this state does not count. Empty for `passed`.
    var reason: String {
        switch self {
        case .failed: "failed"
        case .noEnd: "did not log how it ended"
        case .notMeasured: "was not measured"
        case .noAnswer: "no answer yet"
        case .passed: ""
        }
    }
}

/// The state of one run from its row 0 records, those of `note` included. The first case that matches.
public func exitRunState(_ run: [Record]) -> ExitRunState {
    let results = run.filter { $0.owner == nil }.compactMap(\.tool)
    let answer = latest(run.filter { $0.owner != nil })?.owner
    if results.contains(false) || answer == false { return .failed }

    let flagged = { (record: Record, key: String) in record.numbers[key] == 1 }
    let started = run.contains { flagged($0, Record.startedKey) }
    // Of several records of how it ended, the later one counts.
    let end = latest(run.filter { $0.fired != nil || flagged($0, Record.endedOtherwiseKey) })
    if started, end == nil { return .noEnd }

    let seen = run.contains { flagged($0, Record.seenAtStartKey) }
    if !started || !seen || end?.fired == nil { return .notMeasured }
    return results.contains(true) && answer == true ? .passed : .noAnswer
}
