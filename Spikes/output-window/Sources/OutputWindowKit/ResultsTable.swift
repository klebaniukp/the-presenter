import Foundation

/// The lines of row 0.
let exitConditions = Exit.allCases.map { "accessory/\($0.rawValue)" } + ["regular/key", "regular/mouse"]
private let ladderRows: Set = ["8K", "8P", "9K", "9P"]

/// A row of the results table, with the conditions it always shows.
public typealias ResultRow = (id: String, capability: String, conditions: [String])

private let pinRows: [ResultRow] = [
    ("0", "Each exit works", exitConditions),
    ("1", "Fills the chosen display", ["accessory/still"]),
    ("2", "Cmd-Tab", ["accessory/cmdtab"]),
    ("3", "Mission Control", ["accessory/mission"]),
    (
        "4", "Spaces switching, also to a full-screen app on that display",
        ["accessory/spaces", "accessory/fullscreen", "regular/fullscreen"]
    ),
    ("5", "Finder in use; focus not taken", ["accessory/finder"]),
    ("6", "Unplug and replug", ["accessory/replug", "accessory/replug-port"]),
    ("7", "Sleep, lid closed, mirroring on/off", ["accessory/sleep", "accessory/lid", "accessory/mirror"]),
]

private let policies = ["accessory", "regular"]
private let outputs = ["accessory/window", "accessory/cover"]

/// Each is measured once with Keynote (K) and once with PowerPoint (P).
private let engineRows: [ResultRow] = [
    ("8", "Show window found", policies),
    ("9", "Curtain above the running show", policies),
    (
        "10", "Reveal and hide without flicker (depends on the owner's video)",
        ["accessory/order", "accessory/alpha", "accessory/fade"]
    ),
    ("11", "Curtain holds while the show starts and ends (depends on the owner's video)", ["accessory"]),
    ("13", "Capture delivers frames, also while covered", outputs),
    ("14", "Capture latency (estimated)", outputs),
    ("15", "Capture quality", outputs),
]

/// All rows, in table order. 12 is unused, to keep the ids stable.
public let resultRows: [ResultRow] =
    pinRows
    + engineRows.flatMap { row -> [ResultRow] in
        [
            (row.id + "K", "Keynote: " + row.capability, row.conditions),
            (row.id + "P", "PowerPoint: " + row.capability, row.conditions),
        ]
    }
    + [("16", "Capture permission", [""])]

/// The lines of one row: every measured condition, and the ones always shown. One of those without a
/// level gives way to the same condition with a level, except in the ladder rows.
private func lineConditions(row: String, always: [String], records: [Record]) -> [Condition] {
    var conditions = Set(records.filter { $0.row == row && $0.owner == nil }.map(\.condition))
    let levelled = Set(conditions.filter { $0.level != nil }.map(\.name))
    for name in always where ladderRows.contains(row) || !levelled.contains(name) {
        conditions.insert(Condition(name: name))
    }
    func order(_ condition: Condition) -> (Int, String, Int) {
        (always.firstIndex(of: condition.name) ?? always.count, condition.name, condition.level ?? .min)
    }
    return conditions.sorted { order($0) < order($1) }
}

/// The results as a Markdown table, one line per row and condition, ending with a newline.
/// There is no overall verdict per row.
public func resultsTable(_ records: [Record]) -> String {
    let lines = resultRows.flatMap { id, capability, always in
        lineConditions(row: id, always: always, records: records).map { condition in
            let evidence = Evidence(row: id, condition: condition, records: records)
            let numbers = (evidence.result?.numbers ?? [:]).sorted { $0.key < $1.key }
                .map { "\($0.key)=\(formatted($0.value))" }
                .joined(separator: ", ")
            let space = evidence.owner?.space.map { "Space: \($0.rawValue)" }
            let note = ([evidence.result?.note, space, evidence.owner?.note].compactMap(\.self) + evidence.remarks)
                .filter { !$0.isEmpty }.joined(separator: "; ")
            let name = condition.level.map { "\(condition.name) @\($0)" } ?? condition.name
            return line(
                [id, name, capability, evidence.verdict(row: id).rawValue, numbers, note].map(escaped))
        }
    }
    let header = [line(["Id", "Condition", "Capability", "Verdict", "Numbers", "Note"]), "|---|---|---|---|---|---|"]
    return (header + lines).joined(separator: "\n") + "\n"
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
