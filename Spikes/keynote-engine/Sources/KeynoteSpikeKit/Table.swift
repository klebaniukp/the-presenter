import EngineKit

/// The spec's results table, ids shared with the PowerPoint spike. Id 14 is PowerPoint only.
public let capabilities: [(id: String, name: String)] = [
    ("0", "Permission granted and attributable"),
    ("1", "Open by Apple Event"),
    ("2", "Start from slide 1 regardless of the saved slide"),
    ("3", "Chosen display, presenter view off"),
    ("4", "Next / previous, one build at a time; bursts"),
    ("5", "Slide number (with a hidden slide), count, lag after start and next"),
    ("6", "Go to slide N during a show"),
    ("7", "Notes"),
    ("8", "Stop"),
    ("9", "End of show: Next on the last build; how it is detected"),
    ("10", "Export PNG and PDF, time"),
    ("11", "Works while not frontmost; focus not stolen"),
    ("12", "Dialogs: detect, suppress"),
    ("13", "Video, audio, Magic Move / Morph, action builds (visual)"),
]

/// Merges the records of all runs. A later run of a command supersedes its earlier verdict and note;
/// timings are collected over all runs.
public func resultRows(from records: [LogRecord]) -> [ResultRow] {
    let byRow = Dictionary(grouping: records.filter { $0.row != nil }) { $0.row! }
    return capabilities.map { capability in
        var commands: [String] = []
        var byCommand: [String: [LogRecord]] = [:]
        for record in byRow[capability.id] ?? [] {
            if byCommand[record.command] == nil { commands.append(record.command) }
            byCommand[record.command, default: []].append(record)
        }
        var verdicts: Set<Verdict> = []
        var numbers: [String] = []
        var notes: [String] = []
        for command in commands {
            let records = byCommand[command] ?? []
            if let verdict = records.last(where: { $0.verdict != nil })?.verdict { verdicts.insert(verdict) }
            var parts: [String] = []
            let replies = durations(records.filter { $0.failure == nil }.compactMap(\.replyMilliseconds))
            let failed = records.count { $0.failure != nil }
            if !replies.isEmpty || failed > 0 {
                parts.append("reply " + Stats(durations: replies, failures: failed).summary)
            }
            let lags = durations(records.compactMap(\.effectLagMilliseconds))
            if !lags.isEmpty { parts.append("effect " + Stats(durations: lags).summary) }
            if !parts.isEmpty { numbers.append("\(command): \(parts.joined(separator: ", "))") }
            if let note = records.last(where: { $0.details["note"] != nil })?.details["note"] {
                notes.append("\(command): \(note)")
            }
        }
        return ResultRow(
            id: capability.id, capability: capability.name, verdict: overall(verdicts),
            numbers: numbers.joined(separator: "; "), note: notes.joined(separator: "; "))
    }
}

private func durations(_ milliseconds: [Double]) -> [Duration] {
    milliseconds.map { .nanoseconds(Int64($0 * 1_000_000)) }
}

/// One verdict from the latest verdict of each command.
private func overall(_ verdicts: Set<Verdict>) -> Verdict {
    let found = verdicts.subtracting([.notRun])
    if found.contains(.no), found.contains(.works) || found.contains(.caveat) { return .caveat }
    return [.ask, .no, .caveat, .works].first(where: found.contains) ?? .notRun
}
