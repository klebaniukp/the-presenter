import Foundation

public enum Verdict: String, Codable, Sendable {
    case works, caveat = "works with caveat", no = "doesn't", ask = "look at the screen", notRun = "not run"
}

public struct ResultRow: Equatable, Sendable {
    public let id: String
    public let capability: String
    public let verdict: Verdict
    public let numbers: String
    public let note: String

    public init(id: String, capability: String, verdict: Verdict = .notRun, numbers: String = "", note: String = "") {
        self.id = id
        self.capability = capability
        self.verdict = verdict
        self.numbers = numbers
        self.note = note
    }
}

/// The results as a Markdown table, one line per row, ending with a newline.
public func markdownTable(_ rows: [ResultRow]) -> String {
    let lines = rows.map { row in
        line([row.id, row.capability, row.verdict.rawValue, row.numbers, row.note].map(escaped))
    }
    return ([line(["Id", "Capability", "Verdict", "Numbers", "Note"]), "|---|---|---|---|---|"] + lines)
        .joined(separator: "\n") + "\n"
}

private func line(_ cells: [String]) -> String {
    "| " + cells.joined(separator: " | ") + " |"
}

private func escaped(_ cell: String) -> String {
    cell.replacing("\\", with: "\\\\").replacing("|", with: "\\|")
        .split(whereSeparator: \.isNewline).joined(separator: " ")
}
