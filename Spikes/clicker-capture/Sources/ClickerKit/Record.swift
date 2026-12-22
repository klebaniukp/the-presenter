import Foundation

/// What a run was measured under, such as `C1/USB/root/none`.
public struct Condition: Hashable, Codable, Sendable {
    /// The alias of the clicker, such as `C1`.
    public let clicker: String
    public let transport: String
    /// `user`, `root`, `tap`, `mapping` or `shared`; in row 0 also how it ends, such as `seized/time`.
    public let route: String
    /// The `--env` label.
    public let env: String

    public init(clicker: String, transport: String, route: String, env: String) {
        self.clicker = clicker
        self.transport = transport
        self.route = route
        self.env = env
    }

    public var name: String { [clicker, transport, route, env].filter { !$0.isEmpty }.joined(separator: "/") }
}

/// One JSON line of a run log. A measurement has `owner == nil`; an owner's note has `owner` set, and
/// the run and condition of the run it judges. A run writes one record with a `tool` result per row.
/// Directories and UUIDs are removed from every text when the record is created.
public struct Record: Codable, Equatable, Sendable {
    /// Keys in `numbers`: callback minus timestamp, in milliseconds (row 7).
    public static let medianMsKey = "medianMs"
    public static let p95MsKey = "p95Ms"
    public static let maxMsKey = "maxMs"
    /// Actions fired by the clicker in the run (rows 6, 7, 8).
    public static let pressesKey = "presses"
    /// Down events of one chord less than 250 ms apart (row 7).
    public static let doubleFiresKey = "doubleFires"
    /// Events with learned key codes seen by the witness tap. Absent: no witness ran (row 4).
    public static let witnessKey = "witness"
    /// All key downs the witness saw in the run. 0: it may be blind in this process (row 4).
    public static let witnessAllKey = "witnessAll"
    /// Learned keys sent by the proven keyboard. More than 0: the witness counts mean nothing (row 4).
    public static let keyboardLearnedKey = "keyboardLearned"
    /// 1: the record an exit run writes before it opens the clicker (row 0).
    public static let startedKey = "started"
    /// 1: our client or tap was found when the run began (row 0).
    public static let seenAtStartKey = "seenAtStart"
    /// 1: the run ended for a reason that is no exit (row 0).
    public static let endedOtherwiseKey = "endedOtherwise"
    /// Interfaces of the clicker that were not captured. More than 0 gives a caveat.
    public static let notCapturedKey = "notCaptured"
    /// From arrival to held, in milliseconds (row 9).
    public static let reacquireMsKey = "reacquireMs"
    /// The owner's `--pressed N`, in a note.
    public static let pressedKey = "pressed"

    public let time: Date
    public let row: String
    /// Records of one run of one command share it: `RunLog.id`.
    public let run: String
    public let condition: Condition
    public let tool: Bool?
    public let owner: Bool?
    /// The exit that ended the run (row 0). If a run has two, the later one really ended it.
    public let fired: Exit?
    public let numbers: [String: Double]
    public let note: String

    public init(
        time: Date = Date(), row: String, run: String, condition: Condition, tool: Bool? = nil, owner: Bool? = nil,
        fired: Exit? = nil, numbers: [String: Double] = [:], note: String = ""
    ) {
        self.time = time
        self.row = scrubbed(row)
        self.run = scrubbed(run)
        self.condition = Condition(
            clicker: scrubbed(condition.clicker), transport: scrubbed(condition.transport),
            route: scrubbed(condition.route), env: scrubbed(condition.env))
        self.tool = tool
        self.owner = owner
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

/// The user who ran `sudo`, to whom files made as root are given back. Nil when not root.
func sudoOwner(effectiveUser: uid_t, environment: [String: String]) -> (user: uid_t, group: gid_t)? {
    guard effectiveUser == 0, let user = environment["SUDO_UID"].flatMap(uid_t.init), user != 0 else { return nil }
    // gid_t.max leaves the group unchanged.
    return (user, environment["SUDO_GID"].flatMap(gid_t.init) ?? .max)
}

private func systemError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

/// Appends one JSON line per record. Each line is written at once, so a run that is
/// interrupted keeps everything recorded before.
public final class RunLog: Sendable {
    public let id: String
    private let handle: FileHandle
    private let lock = NSLock()

    /// Creates a new file for this run in `directory` (`runs/`, ignored by git). Neither may be a
    /// symbolic link, because `seize` writes here as root.
    public init(directory: URL, command: String) throws {
        try FileManager.default.createDirectory(
            at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        id = "\(formatter.string(from: Date()))-\(ProcessInfo.processInfo.processIdentifier)-\(command)"

        // With a trailing slash, a link would be followed despite O_NOFOLLOW.
        var path = directory.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let made = mkdir(path, 0o755) == 0
        guard made || errno == EEXIST else { throw systemError() }
        let folder = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folder >= 0 else { throw systemError() }
        defer { close(folder) }
        let file = openat(folder, "\(id).jsonl", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard file >= 0 else { throw systemError() }
        handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)

        if let owner = sudoOwner(effectiveUser: geteuid(), environment: ProcessInfo.processInfo.environment) {
            if made, fchown(folder, owner.user, owner.group) != 0 { throw systemError() }
            guard fchown(file, owner.user, owner.group) == 0 else { throw systemError() }
        }
    }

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
