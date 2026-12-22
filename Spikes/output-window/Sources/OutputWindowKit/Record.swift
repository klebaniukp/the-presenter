import Foundation

/// What a run was measured under, such as `accessory/order` at level 1000. Empty name: row 16.
public struct Condition: Hashable, Codable, Sendable {
    public let name: String
    public let level: Int?

    public init(name: String, level: Int? = nil) {
        self.name = name
        self.level = level
    }
}

/// The owner's answer to "which Space is the slideshow in" (row 8).
public enum Space: String, Codable, Sendable {
    case own, shared, unsure
}

/// One JSON line of a run log. A measurement has `owner == nil`; an owner's note has `owner` set, and
/// the run and condition of the run it judges. A run writes one record with a `tool` result per row;
/// its steps and samples have none. Directories and UUIDs are removed from every text when the record
/// is created.
public struct Record: Codable, Equatable, Sendable {
    /// Key in `numbers`: median capture latency in milliseconds (row 14).
    public static let medianMsKey = "medianMs"
    /// Key in `numbers`: windows of other apps that were above ours. More than 0 gives a caveat.
    public static let othersAboveKey = "othersAbove"
    /// Key in `numbers`: the id of the test window, in the record of its making.
    static let windowKey = "window"

    public let time: Date
    public let row: String
    /// Records of one run of one command share it: `RunLog.id`.
    public let run: String
    public let condition: Condition
    public let tool: Bool?
    public let owner: Bool?
    /// Row 8 notes only. It never changes a verdict.
    public let space: Space?
    /// The exit that closed the window. If a run has two, the later one really ended it.
    public let fired: Exit?
    public let numbers: [String: Double]
    public let note: String

    public init(
        time: Date = Date(), row: String, run: String, condition: Condition, tool: Bool? = nil, owner: Bool? = nil,
        space: Space? = nil, fired: Exit? = nil, numbers: [String: Double] = [:], note: String = ""
    ) {
        self.time = time
        self.row = scrubbed(row)
        self.run = scrubbed(run)
        self.condition = Condition(name: scrubbed(condition.name), level: condition.level)
        self.tool = tool
        self.owner = owner
        self.space = space
        self.fired = fired
        self.numbers = Dictionary(numbers.map { (scrubbed($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.note = scrubbed(note)
    }
}

/// Removes UUIDs and the directories of absolute paths, file URLs and colon-separated (HFS) paths.
/// Paths may contain spaces, so everything between the first and the last separator on a line goes:
/// it can remove words between two paths, but never leaves a directory. "1/2" is not a path.
func scrubbed(_ text: String) -> String {
    text.replacing(NSHomeDirectory(), with: "~")
        .replacing(/(^|[^\w\/])(?:file:\/\/[^\/\n]*|~)?\/(?:[^\n]*\/)?/.anchorsMatchLineEndings()) { $0.output.1 }
        .replacing(/[^:\n"'“(]*:(?:Users|Volumes|private|Library|Applications):(?:[^\n]*:)?/, with: "")
        .replacing(/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/, with: "(uuid)")
}

/// Appends one JSON line per record. Each line is written at once, so a run that is
/// interrupted keeps everything recorded before.
public final class RunLog: Sendable {
    public let id: String
    private let handle: FileHandle
    private let lock = NSLock()

    /// Creates a new file for this run in `directory` (`runs/`, ignored by git).
    public init(directory: URL, command: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        id = "\(formatter.string(from: Date()))-\(ProcessInfo.processInfo.processIdentifier)-\(command)"
        let url = directory.appending(path: "\(id).jsonl")
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
    }

    deinit { try? handle.close() }

    public func append(_ record: Record) throws {
        let encoder = JSONEncoder()
        // Not ISO 8601: it drops the fraction of a second, and notes are ordered against measurements.
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let line = try encoder.encode(record) + Data("\n".utf8)
        try lock.withLock { try handle.write(contentsOf: line) }
    }

    /// All records of all runs in `directory`, oldest run first. A line cut off by an interrupted run
    /// is counted, not fatal. A missing directory means no runs.
    public static func read(directory: URL) throws -> (records: [Record], unreadableLines: Int) {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return ([], 0) }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var records: [Record] = []
        var unreadableLines = 0
        for file in files {
            for line in try Data(contentsOf: file).split(separator: UInt8(ascii: "\n")) {
                if let record = try? decoder.decode(Record.self, from: line) {
                    records.append(record)
                } else {
                    unreadableLines += 1
                }
            }
        }
        return (records, unreadableLines)
    }
}
