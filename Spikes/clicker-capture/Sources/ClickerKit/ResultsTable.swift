import Foundation

/// The lines of row 0.
public let exitRoutes =
    Exit.allCases.map { "shared/\($0.rawValue)" }
    + ["seized-user", "seized-root"].flatMap { held in Exit.underSeize.map { "\(held)/\($0.rawValue)" } }
    + Exit.underTap.map { "tap/\($0.rawValue)" }

/// A row of the results table, with the routes it always shows.
public typealias ResultRow = (id: String, capability: String, routes: [String])

public let resultRows: [ResultRow] = [
    ("0", "Each exit works", exitRoutes),
    ("1", "Identity", ["shared"]),
    ("2", "Learn", ["shared"]),
    ("3", "Seize", ["user", "root"]),
    ("4", "Other apps get nothing", ["user", "root"]),
    ("5", "Laptop keyboard unaffected", ["user", "root"]),
    ("6", "Actions correct", ["user", "root"]),
    ("7", "Latency (Mac side only)", ["shared", "user", "root"]),
    ("8", "Sleep and wake", ["shared"]),
    ("9", "Drop and reconnect", ["user", "root"]),
    ("10", "Tap fallback", ["tap"]),
    ("11", "Key mapping (manual)", ["mapping"]),
]

/// The lines of one row: every measured condition, and for each measured clicker, transport and env
/// the routes always shown. Without any measurement, those routes alone.
private func lineConditions(_ always: [String], measured: Set<Condition>) -> [Condition] {
    var conditions = measured
    // For an empty log, one blank context: the routes alone.
    let contexts =
        measured.isEmpty
        ? [Condition(clicker: "", transport: "", route: "", env: "")] : Array(measured)
    for context in contexts {
        for route in always {
            conditions.insert(
                Condition(clicker: context.clicker, transport: context.transport, route: route, env: context.env))
        }
    }
    let order = Dictionary(uniqueKeysWithValues: always.enumerated().map { ($1, $0) })
    func key(_ c: Condition) -> (String, String, String, Int, String) {
        (c.clicker, c.transport, c.env, order[c.route] ?? always.count, c.route)
    }
    return conditions.sorted { key($0) < key($1) }
}

private struct LineKey: Hashable {
    let row: String
    let condition: Condition
}

/// The results as a Markdown table, one line per row and condition, ending with a newline.
/// There is no overall verdict per row.
public func resultsTable(_ records: [Record]) -> String {
    let controls = Controls(records)
    let starts = runStarts(records)
    let logged = Dictionary(grouping: records) { LineKey(row: $0.row, condition: $0.condition) }
    var measured: [String: Set<Condition>] = [:]
    for record in records where record.owner == nil { measured[record.row, default: []].insert(record.condition) }

    let lines = resultRows.flatMap { id, capability, always in
        lineConditions(always, measured: measured[id] ?? []).map { condition in
            let mine = logged[LineKey(row: id, condition: condition)] ?? []
            let evidence = Evidence(mine, controls: controls, starts: starts)
            let note = ([evidence.result?.note, evidence.owner?.note].compactMap(\.self) + evidence.remarks)
                .filter { !$0.isEmpty }.joined(separator: "; ")
            return line(
                [id, condition.name, capability, evidence.verdict(row: id).rawValue, numbers(id, evidence), note]
                    .map(escaped))
        }
    }
    let header = [line(["Id", "Condition", "Capability", "Verdict", "Numbers", "Note"]), "|---|---|---|---|---|---|"]
    return (header + lines).joined(separator: "\n") + "\n"
}

/// The numbers of the result, then the owner's count, and in row 8 the presses lost.
private func numbers(_ row: String, _ evidence: Evidence) -> String {
    var cells = (evidence.result?.numbers ?? [:]).sorted { $0.key < $1.key }
        .map { "\($0.key)=\(formatted($0.value))" }
    if let pressed = evidence.owner?.numbers[Record.pressedKey] {
        cells.append("\(Record.pressedKey)=\(formatted(pressed))")
        if row == "8", let counted = evidence.result?.numbers[Record.pressesKey] {
            cells.append("lost=\(formatted(max(0, pressed - counted)))")
        }
    }
    return cells.joined(separator: ", ")
}

private func formatted(_ value: Double) -> String {
    if let whole = Int(exactly: value) { return String(whole) }
    return String(format: "%.1f", value)
}

private func line(_ cells: [String]) -> String {
    "| " + cells.joined(separator: " | ") + " |"
}

private func escaped(_ cell: String) -> String {
    cell.replacing("\\", with: "\\\\").replacing("|", with: "\\|")
        .split(whereSeparator: \.isNewline).joined(separator: " ")
}
