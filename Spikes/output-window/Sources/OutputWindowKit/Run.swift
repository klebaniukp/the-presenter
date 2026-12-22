/// Where records go: `RunLog`, or a fake in tests.
public protocol RecordSink: Sendable {
    var id: String { get }
    func append(_ record: Record) throws
}

extension RunLog: RecordSink {}

/// What a run says about one row. `tool` nil: not measured.
public struct Outcome: Equatable, Sendable {
    public let tool: Bool?
    public var numbers: [String: Double]
    public var note: String

    public init(_ tool: Bool?, numbers: [String: Double] = [:], note: String = "") {
        self.tool = tool
        self.numbers = numbers
        self.note = note
    }
}

/// One run of a command that shows a window. It leaves a record for each of its rows from the start, so
/// even a run that is killed can be found, and exactly one result record per row at the end.
@MainActor
public final class Run {
    public let rows: [String]
    public let condition: Condition
    public let say: (String) -> Void
    let sink: any RecordSink
    public private(set) var outcomes: [String: Outcome] = [:]

    public init(
        rows: [String], condition: Condition, sink: any RecordSink, say: @escaping (String) -> Void
    ) throws {
        self.rows = rows
        self.condition = condition
        self.sink = sink
        self.say = say
        for row in rows { try step(row: row, note: "started") }
    }

    /// True if the tool has a result, good or bad, for every row.
    public var measured: Bool { rows.allSatisfy { outcomes[$0]?.tool != nil } }

    /// A step, without a result. Filed under the first row unless told otherwise.
    public func step(row: String? = nil, numbers: [String: Double] = [:], note: String) throws {
        try sink.append(
            Record(row: row ?? rows[0], run: sink.id, condition: condition, numbers: numbers, note: note))
    }

    /// The result of one row. The first one counts.
    public func finish(_ row: String, _ outcome: Outcome) throws {
        guard outcomes[row] == nil else { return }
        outcomes[row] = outcome
        try sink.append(
            Record(
                row: row, run: sink.id, condition: condition, tool: outcome.tool, numbers: outcome.numbers,
                note: outcome.note))
    }

    /// Rows without a result end as "not measured".
    public func finishRest(reason: String) throws {
        for row in rows { try finish(row, Outcome(nil, note: "not measured: \(reason)")) }
    }

    /// What the owner types to answer for this run.
    public var noteCommands: [String] {
        rows.map { row in
            let space = row == "8K" || row == "8P" ? " --space own|shared|unsure" : ""
            return "output-spike note \(row) --run \(sink.id) yes|no\(space) [\"text\"]"
        }
    }
}
