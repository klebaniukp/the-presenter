import Foundation

/// One line of a run log. Every text is stripped of directories when the record is created.
public struct LogRecord: Codable, Equatable, Sendable {
    public struct Failure: Codable, Equatable, Sendable {
        public let kind: AEFailure.Kind
        public let code: Int
        public let message: String
    }

    public let time: Date
    public let command: String
    /// Results table id ("4"), if the record belongs to a row.
    public let row: String?
    public let verdict: Verdict?
    public let replyMilliseconds: Double?
    public let effectLagMilliseconds: Double?
    public let failure: Failure?
    /// File name only.
    public let file: String?
    /// Anything else worth keeping, such as `"slide": "3"`.
    public let details: [String: String]

    public init(
        time: Date = Date(), command: String, row: String? = nil, verdict: Verdict? = nil,
        reply: Duration? = nil, effectLag: Duration? = nil, failure: AEFailure? = nil,
        file: URL? = nil, details: [String: String] = [:]
    ) {
        self.time = time
        self.command = withoutDirectories(command)
        self.row = row.map(withoutDirectories)
        self.verdict = verdict
        replyMilliseconds = reply?.milliseconds
        effectLagMilliseconds = effectLag?.milliseconds
        self.failure = failure.map {
            Failure(kind: $0.kind, code: $0.code, message: withoutDirectories($0.message))
        }
        self.file = file.map { withoutDirectories($0.lastPathComponent) }
        self.details = Dictionary(
            details.map { (withoutDirectories($0.key), withoutDirectories($0.value)) },
            uniquingKeysWith: { first, _ in first })
    }

    public init(
        sample: Sample, row: String? = nil, verdict: Verdict? = nil, effectLag: Duration? = nil,
        file: URL? = nil, details: [String: String] = [:]
    ) {
        self.init(
            command: sample.command, row: row, verdict: verdict, reply: sample.reply, effectLag: effectLag,
            failure: sample.failure, file: file, details: details)
    }
}

/// Removes directories from absolute paths, file URLs and colon-separated (HFS) paths inside a text.
/// Paths may contain spaces, so everything between the first and the last separator on a line goes:
/// it can remove words between two paths, but never leaves a directory. "1/2" is not a path.
func withoutDirectories(_ text: String) -> String {
    text.replacing(NSHomeDirectory(), with: "~")
        .replacing(/(^|[^\w\/])(?:file:\/\/[^\/\n]*|~)?\/(?:[^\n]*\/)?/.anchorsMatchLineEndings()) { $0.output.1 }
        .replacing(/[^:\n"'“(]*:(?:Users|Volumes|private|Library|Applications):(?:[^\n]*:)?/, with: "")
}

/// Appends one JSON line per record. Each line is written at once, so a run that is
/// interrupted keeps everything recorded before.
public final class RunLog: Sendable {
    public let url: URL
    private let handle: FileHandle
    private let lock = NSLock()

    /// Creates a new file for this run in `directory` (`Spikes/<name>/runs/`, ignored by git).
    public init(directory: URL, name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let run = "\(formatter.string(from: Date()))-\(ProcessInfo.processInfo.processIdentifier)-\(name).jsonl"
        url = directory.appending(path: run)
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
    }

    deinit { try? handle.close() }

    public func append(_ record: LogRecord) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let line = try encoder.encode(record) + Data("\n".utf8)
        try lock.withLock { try handle.write(contentsOf: line) }
    }

    /// All records of all runs in `directory`, oldest run first. A line cut off by an interrupted run
    /// is counted, not fatal. A missing directory means no runs.
    public static func read(directory: URL) throws -> (records: [LogRecord], unreadableLines: Int) {
        guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) else { return ([], 0) }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var records: [LogRecord] = []
        var unreadableLines = 0
        for file in files {
            for line in try Data(contentsOf: file).split(separator: UInt8(ascii: "\n")) {
                if let record = try? decoder.decode(LogRecord.self, from: line) {
                    records.append(record)
                } else {
                    unreadableLines += 1
                }
            }
        }
        return (records, unreadableLines)
    }
}
