import EngineKit
import Foundation

/// Ids of the results table, the same in both FINDINGS files.
enum RowID {
    static let permission = "0", open = "1", start = "2", display = "3", stepping = "4", position = "5"
    static let goto = "6", notes = "7", stop = "8", endOfShow = "9", export = "10", focus = "11"
    static let dialogs = "12", media = "13", clicks = "14"
}

let capabilities: [(id: String, capability: String)] = [
    (RowID.permission, "Permission granted and attributable"),
    (RowID.open, "Open by Apple Event"),
    (RowID.start, "Start from slide 1 regardless of the saved slide"),
    (RowID.display, "Chosen display, presenter view off"),
    (RowID.stepping, "Next / previous, one build at a time; bursts"),
    (RowID.position, "Slide number (with a hidden slide), count, lag after start and next"),
    (RowID.goto, "Go to slide N during a show"),
    (RowID.notes, "Notes"),
    (RowID.stop, "Stop"),
    (RowID.endOfShow, "End of show: Next on the last build; how it is detected"),
    (RowID.export, "Export PNG and PDF, time"),
    (RowID.focus, "Works while not frontmost; focus not stolen"),
    (RowID.dialogs, "Dialogs: detect, suppress"),
    (RowID.media, "Video, audio, Magic Move / Morph, action builds (visual)"),
    (RowID.clicks, "PowerPoint only: click count (XML vs `print steps` vs real)"),
]

/// Merges all runs. A record with a verdict replaces the earlier verdict of the same subcommand, so
/// repeating a step corrects it; across subcommands the worst verdict of a row wins.
/// Records with a time feed the numbers of their row, each subcommand on its own.
func resultRows(from records: [LogRecord]) -> [ResultRow] {
    struct Times {
        var replies: [Duration] = []
        var failures = 0
        var lags: [Duration] = []
    }
    struct Row {
        var timed: [String] = []
        var times: [String: Times] = [:]
        var commands: [String] = []
        var latest: [String: (verdict: Verdict, note: String)] = [:]
    }
    var rows: [String: Row] = [:]
    for record in records {
        guard let id = record.row else { continue }
        var row = rows[id] ?? Row()
        if record.replyMilliseconds != nil || record.effectLagMilliseconds != nil {
            // An event is logged under its own name, with the subcommand beside it.
            let command = record.details["subcommand"] ?? record.command
            if row.times[command] == nil { row.timed.append(command) }
            var times = row.times[command] ?? Times()
            if let reply = record.replyMilliseconds {
                if record.failure == nil { times.replies.append(.seconds(reply / 1000)) } else { times.failures += 1 }
            }
            if let lag = record.effectLagMilliseconds { times.lags.append(.seconds(lag / 1000)) }
            row.times[command] = times
        }
        if let verdict = record.verdict {
            if row.latest[record.command] == nil { row.commands.append(record.command) }
            row.latest[record.command] = (verdict, record.details["note"] ?? "")
        }
        rows[id] = row
    }

    return capabilities.map { id, capability in
        guard let row = rows[id] else { return ResultRow(id: id, capability: capability) }
        var numbers: [String] = []
        for command in row.timed {
            guard let times = row.times[command] else { continue }
            if !times.replies.isEmpty || times.failures > 0 {
                let stats = Stats(durations: times.replies, failures: times.failures)
                numbers.append("\(command) reply: \(stats.summary)")
            }
            if !times.lags.isEmpty {
                numbers.append("\(command) effect lag: \(Stats(durations: times.lags).summary)")
            }
        }
        let latest = row.commands.compactMap { command in row.latest[command].map { (command, $0) } }
        let notes = latest.filter { !$0.1.note.isEmpty }.map { "\($0.0): \($0.1.note)" }
        return ResultRow(
            id: id, capability: capability,
            verdict: latest.map(\.1.verdict).max { severity($0) < severity($1) } ?? .notRun,
            numbers: numbers.joined(separator: "; "), note: notes.joined(separator: "; "))
    }
}

private func severity(_ verdict: Verdict) -> Int {
    switch verdict {
    case .notRun: 0
    case .works: 1
    case .ask: 2
    case .caveat: 3
    case .no: 4
    }
}
