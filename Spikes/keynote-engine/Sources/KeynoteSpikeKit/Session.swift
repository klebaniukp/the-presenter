import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

public enum ExitCode {
    public static let done: Int32 = 0
    public static let failed: Int32 = 1
    public static let usage: Int32 = 2
    public static let permission: Int32 = 3
}

/// How long the tool waits for an effect, which is not an event timeout. Tests shorten these.
public struct Timings: Sendable {
    public var poll: Duration = .milliseconds(10)
    /// "no change within 2 s".
    public var effect: Duration = .seconds(2)
    /// For the slideshow window and position after `start`.
    public var showStart: Duration = .seconds(10)
    /// For the document to be listed after `open`.
    public var open: Duration = DefaultTimeout.openOrStart
    /// A burst has settled when the position did not change for this long.
    public var settle: Duration = .seconds(1)
    public var settleLimit: Duration = .seconds(10)
    /// How long one sign of the end of a show may trail another: `end-test` keeps sampling this long
    /// after the first, and `next` watches this long after the slide number moved.
    public var afterEnd: Duration = .seconds(1)
    public var watchPoll: Duration = .milliseconds(100)

    public init() {}
}

public struct AppStatus: Sendable {
    public var pid: Int?
    public var version: String?

    public init(pid: Int?, version: String?) {
        self.pid = pid
        self.version = version
    }
}

/// Everything outside the tool. The executable fills it with the real system, tests with fakes.
/// Subcommands run on one thread, which must be the main one for the focus readings to be true.
public struct Environment {
    public var sender: any EventSending
    /// May show the permission prompt. Only `probe --ask` uses it.
    public var askingSender: any EventSending
    public var app: () -> AppStatus
    public var windows: (_ pid: Int) -> [WindowInfo]
    public var displays: () -> [DisplayInfo]
    public var frontmost: () -> FrontmostApp?
    /// Opens the file in Keynote without bringing it forward, launching it if needed.
    public var openDeck: (URL) throws -> Void
    public var pause: (Duration) -> Void
    public var output: (String) -> Void
    public var log: (LogRecord) -> Void
    public var readLog: () throws -> (records: [LogRecord], unreadableLines: Int)
    public var timings: Timings

    public init(
        sender: any EventSending, askingSender: any EventSending,
        app: @escaping () -> AppStatus,
        windows: @escaping (Int) -> [WindowInfo],
        displays: @escaping () -> [DisplayInfo],
        frontmost: @escaping () -> FrontmostApp?,
        openDeck: @escaping (URL) throws -> Void,
        pause: @escaping (Duration) -> Void,
        output: @escaping (String) -> Void,
        log: @escaping (LogRecord) -> Void,
        readLog: @escaping () throws -> (records: [LogRecord], unreadableLines: Int),
        timings: Timings = Timings()
    ) {
        self.sender = sender
        self.askingSender = askingSender
        self.app = app
        self.windows = windows
        self.displays = displays
        self.frontmost = frontmost
        self.openDeck = openDeck
        self.pause = pause
        self.output = output
        self.log = log
        self.readLog = readLog
        self.timings = timings
    }
}

/// Ends a subcommand with a message and an exit code.
struct Halt: Error {
    var code = ExitCode.failed
    let message: String

    static func permission(_ failure: AEFailure) -> Halt {
        Halt(
            code: ExitCode.permission,
            message: """
                Permission missing: \(failure.message) (\(failure.code)).
                System Settings > Privacy & Security > Automation: allow the app that runs this tool \
                (usually your terminal) to control Keynote. To be asked, run `keynote-spike probe --ask`.
                """)
    }
}

extension AEFailure {
    var isPermission: Bool { kind == .needsConsent || kind == .notPermitted }

    /// What a note says about a failure. Notes reach the pasted results table, and the app's own text
    /// may name a deck; that text stays on the terminal and in the run log's `failure` field.
    var tableNote: String { "error \(code), \(kind.rawValue)" }

    /// A timeout or a vanished app says nothing final about the capability; an error from the app does.
    var verdict: Verdict { kind == .other ? .no : .ask }
}

extension AEValue {
    var intValue: Int? { if case .int(let value) = self { value } else { nil } }
    var boolValue: Bool? { if case .bool(let value) = self { value } else { nil } }
    var textValue: String? { if case .text(let value) = self { value } else { nil } }

    var shown: String {
        switch self {
        case .none: "nothing"
        case .int(let value): "\(value)"
        case .real(let value): "\(value)"
        case .bool(let value): "\(value)"
        case .text(let value): value
        default: "a value this tool does not read"
        }
    }
}

extension Duration {
    var ms: String { String(format: "%.1f ms", locale: Locale(identifier: "en_US_POSIX"), milliseconds) }
}

/// One run of one subcommand.
final class Session {
    let env: Environment
    private let timeoutOverride: Duration?

    init(environment: Environment, timeout: Duration?) {
        env = environment
        timeoutOverride = timeout
    }

    var timings: Timings { env.timings }
    func say(_ line: String) { env.output(line) }

    func timeout(_ standard: Duration) -> Duration { timeoutOverride ?? standard }

    // MARK: Events

    /// Sends once and times it. Permission missing ends the run; a timeout also goes into row 12.
    /// `baseline` is what a timeout is compared with; a caller that must not pause takes it once.
    func send(
        _ event: AppleEvent, _ standard: Duration = DefaultTimeout.command, baseline: [WindowInfo]? = nil
    ) throws -> Measured {
        let windowsBefore = baseline ?? windows()
        let measured = env.sender.measure(event, timeout: timeout(standard))
        guard case .failure(let failure) = measured.result else { return measured }
        if failure.isPermission { throw Halt.permission(failure) }
        if failure.kind == .timeout {
            let before = windowsBefore.map(\.id)
            let new = windows().filter { !before.contains($0.id) }
            let note = "no reply to \(event.name); \(windowsBefore.count) windows before, \(new.count) new"
            record("timeout: \(event.name)", row: "12", verdict: .ask, measured: measured, note: note)
            say("Timeout. Windows: \(note). A dialog on screen? The command is not sent again.")
        }
        return measured
    }

    /// One read without logging, for polling.
    func peek(_ event: AppleEvent) -> AEValue? {
        try? env.sender.send(event, timeout: timeout(DefaultTimeout.command))
    }

    /// A read the subcommand cannot do without.
    func require(_ event: AppleEvent) throws -> AEValue {
        switch try send(event).result {
        case .success(let value): return value
        case .failure(let failure):
            throw Halt(message: "Could not \(event.name): \(failure.message) (\(failure.code)).")
        }
    }

    func slideNumber() -> Int? { peek(Keynote.slideNumber)?.intValue }
    func isPlaying() -> Bool? { peek(Keynote.playing)?.boolValue }

    // MARK: Preconditions

    @discardableResult
    func requireRunning() throws -> Int {
        guard let pid = env.app().pid else {
            throw Halt(message: "Keynote is not running. Open a deck with `keynote-spike open <deck>`.")
        }
        return pid
    }

    func documentCount() throws -> Int {
        guard let count = try require(Keynote.documentCount).intValue else {
            throw Halt(message: "Keynote did not answer with a document count.")
        }
        return count
    }

    /// Returns the slide count of document 1.
    @discardableResult
    func requireDocument() throws -> Int {
        try requireRunning()
        let documents = try documentCount()
        guard documents > 0 else { throw Halt(message: "No document is open in Keynote.") }
        if documents > 1 { say("Warning: \(documents) documents are open; the front one is used.") }
        guard let slides = try require(Keynote.slideCount).intValue else {
            throw Halt(message: "Keynote did not answer with a slide count.")
        }
        return slides
    }

    /// A show is running when `playing` reads true or a window covers a whole display: `playing` is
    /// deprecated and may read false during a real show. Refuses when neither holds, and prints and
    /// logs which one it was. True when `playing` read true.
    @discardableResult
    func requireShow(_ command: String) throws -> Bool {
        var playing = false
        if case .success(.bool(true)) = try send(Keynote.playing).result { playing = true }
        guard playing || !coveringWindows().isEmpty else {
            throw Halt(message: "No slideshow is playing. Run `keynote-spike start` first.")
        }
        let signal = playing ? "playing" : "window covering a display"
        say("show seen by: \(signal)")
        record("show seen: \(command)", row: nil, details: ["show seen by": signal])
        return playing
    }

    // MARK: Windows and focus

    func windows() -> [WindowInfo] {
        env.app().pid.map(env.windows) ?? []
    }

    func newWindows(since ids: Set<Int>) -> [WindowInfo] {
        windows().filter { !ids.contains($0.id) }
    }

    /// The windows that cover a whole display, as a slideshow does.
    func coveringWindows() -> [WindowInfo] {
        let displays = env.displays()
        return windows().filter { window in displays.contains { window.bounds.contains($0.bounds) } }
    }

    func largest(_ windows: [WindowInfo]) -> WindowInfo? {
        windows.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    func describe(_ window: WindowInfo) -> String {
        let size = "\(Int(window.bounds.width))x\(Int(window.bounds.height))"
        let place = "at \(Int(window.bounds.minX)),\(Int(window.bounds.minY))"
        return "window \(window.id), layer \(window.layer), \(size) \(place), \(describe(display: window.displayID))"
    }

    func describe(display id: UInt32?) -> String {
        let displays = env.displays()
        guard let id, let index = displays.firstIndex(where: { $0.id == id }) else { return "on no display" }
        return "display \(index + 1) of \(displays.count)\(index == 0 ? " (main)" : "")"
    }

    /// Row 11. Says nothing when Keynote was already in front.
    func recordFocus(_ command: String, before: FrontmostApp?, effectSeen: Bool) {
        let after = env.frontmost()
        let change = FocusChange(before: before, after: after)
        say("Frontmost: \(before?.name ?? "unknown") before, \(after?.name ?? "unknown") after.")
        let pid = env.app().pid
        let verdict: Verdict?
        let note: String
        if before == nil || after == nil {
            (verdict, note) = (.ask, "the frontmost app could not be read")
        } else if before?.pid == pid {
            (verdict, note) = (nil, "Keynote was frontmost, so this run says nothing about focus")
        } else if change.changed {
            (verdict, note) = after?.pid == pid
                ? (.no, "Keynote came to the front") : (.ask, "another app came to the front")
        } else {
            (verdict, note) = effectSeen
                ? (.works, "Keynote stayed in the background and the command took effect")
                : (.ask, "focus not taken; no effect was measured")
        }
        record("focus: \(command)", row: "11", verdict: verdict, note: note)
    }

    // MARK: Log

    func record(
        _ command: String, row: String?, verdict: Verdict? = nil, measured: Measured? = nil,
        effectLag: Duration? = nil, file: URL? = nil, note: String? = nil, details: [String: String] = [:]
    ) {
        var details = details
        details["note"] = note
        env.log(LogRecord(
            command: command, row: row, verdict: verdict, reply: measured?.sample.reply,
            effectLag: effectLag, failure: measured?.sample.failure, file: file, details: details))
    }
}
