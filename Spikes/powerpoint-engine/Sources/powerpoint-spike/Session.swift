import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

/// Everything a subcommand touches outside itself, so the tests run without PowerPoint.
struct Environment {
    var sender: any EventSending
    var appPID: () -> Int?
    var appVersion: () -> String?
    var windows: (_ pid: Int) -> [WindowInfo]
    var displays: () -> [DisplayInfo]
    var frontmost: @Sendable () -> FrontmostApp?
    /// Opens the file in PowerPoint without activating it, launching PowerPoint if needed.
    var openFile: (URL) throws -> Void
    var output: (String) -> Void
    var log: (LogRecord) -> Void
    /// How long a change is waited for after a reply.
    var effectTimeout: Duration = .seconds(2)
    /// How long `start` waits for the show to appear.
    var startTimeout: Duration = .seconds(10)
    var poll: Duration = .milliseconds(10)
    /// Between two looks of `watch`, and between two looks for exported files.
    var watchInterval: Duration = .milliseconds(100)
}

enum CommandError: Error, Equatable {
    /// The message is the tool's own text, so it may go into the table.
    case failed(String)
    /// An event that failed. The app's text is for the terminal only.
    case event(String, AEFailure)
    /// Exit code 3.
    case permission(AEFailure)

    var note: String {
        switch self {
        case .failed(let message): message
        case .event(let name, let failure): "\(name): \(brief(failure))"
        case .permission(let failure): brief(failure)
        }
    }
}

/// What the running show says. A nil field could not be read.
struct ShowState: Equatable {
    var windows: Int?
    var state: String?
    var position: Int?
    var slide: Int?

    /// A field that could not be read, then or now, is not a change.
    func changed(from before: ShowState) -> Bool {
        func differs<T: Equatable>(_ now: T?, _ then: T?) -> Bool { now != nil && then != nil && now != then }
        return differs(windows, before.windows) || differs(state, before.state)
            || differs(position, before.position) || differs(slide, before.slide)
    }

    var isOver: Bool { windows == 0 || state == "done" }
}

func describe(_ failure: AEFailure) -> String {
    "\(failure.kind.rawValue) (\(failure.code)): \(failure.message)"
}

/// Kind and code, for the table, which gets pasted elsewhere: the app's error text may name a deck.
func brief(_ failure: AEFailure) -> String {
    "\(failure.kind.rawValue) (\(failure.code))"
}

func milliseconds(_ duration: Duration) -> String {
    String(format: "%.1f ms", locale: Locale(identifier: "en_US_POSIX"), duration.milliseconds)
}

func text(_ number: Int?) -> String { number.map(String.init) ?? "?" }

struct Session {
    var environment: Environment
    /// `--timeout`.
    let override: Duration?
    /// The running subcommand; the table keeps the times of each apart.
    var subcommand = ""

    func print(_ line: String) { environment.output(line) }

    func timeout(_ fallback: Duration = DefaultTimeout.command) -> Duration { override ?? fallback }

    // MARK: - Events

    /// Sends once and times it. A missing permission ends the subcommand; nothing is retried.
    /// - Parameter failureRow: a row the event only belongs to when it fails.
    func measure(
        _ event: AppleEvent, timeout fallback: Duration = DefaultTimeout.command, row: String? = nil,
        failureRow: String? = nil, file: URL? = nil
    ) throws(CommandError) -> Measured {
        let measured = environment.sender.measure(event, timeout: timeout(fallback))
        let belongsTo = measured.sample.failure == nil ? row : failureRow ?? row
        environment.log(
            LogRecord(sample: measured.sample, row: belongsTo, file: file, details: ["subcommand": subcommand]))
        if let failure = measured.sample.failure, failure.kind == .needsConsent || failure.kind == .notPermitted {
            throw .permission(failure)
        }
        return measured
    }

    /// A read that is not logged, for polling and preconditions.
    func read(_ event: AppleEvent) throws(CommandError) -> Result<AEValue, AEFailure> {
        let result = Result { () throws(AEFailure) in try environment.sender.send(event, timeout: timeout()) }
        if case .failure(let failure) = result, failure.kind == .needsConsent || failure.kind == .notPermitted {
            throw .permission(failure)
        }
        return result
    }

    func int(_ event: AppleEvent) throws(CommandError) -> Int? {
        if case .success(.int(let value)) = try read(event) { return value }
        return nil
    }

    /// A read the subcommand cannot do without.
    func requiredInt(_ event: AppleEvent) throws(CommandError) -> Int {
        switch try read(event) {
        case .success(.int(let value)): return value
        case .success(let value):
            print("\(event.name): got \(value)")
            throw .failed("\(event.name): unexpected reply")
        case .failure(let failure): throw .event(event.name, failure)
        }
    }

    // MARK: - State

    func requirePresentation() throws(CommandError) {
        guard try requiredInt(PPT.countPresentations) > 0 else {
            throw .failed("no presentation is open; run open <deck> first")
        }
    }

    func requireShow() throws(CommandError) {
        guard try requiredInt(PPT.countShowWindows) > 0 else {
            throw .failed("no slide show is running; run start first")
        }
    }

    func showState() throws(CommandError) -> ShowState {
        var now = ShowState(windows: try int(PPT.countShowWindows))
        // Without a show window there is nothing else to ask.
        guard now.windows != 0 else { return now }
        if case .success(.enumCode(let code)) = try read(PPT.slideState) {
            now.state = PPT.stateNames[code] ?? code
        }
        now.position = try int(PPT.currentShowPosition)
        now.slide = try int(PPT.slideIndex)
        return now
    }

    // MARK: - Waiting

    /// Polls until the condition holds; nil after the effect timeout, or after `limit`. A read that throws
    /// ends nothing: the event that started the wait has already reported a missing permission.
    func lag(
        since start: ContinuousClock.Instant, within limit: Duration? = nil, until condition: () throws -> Bool
    ) -> Duration? {
        waitUntil(since: start, poll: environment.poll, timeout: limit ?? environment.effectTimeout) {
            (try? condition()) ?? false
        }
    }

    func windows() -> [WindowInfo] {
        environment.appPID().map(environment.windows) ?? []
    }

    // MARK: - Results

    func verdict(
        _ row: String, _ command: String, _ verdict: Verdict, _ note: String, effectLag: Duration? = nil,
        file: URL? = nil
    ) {
        environment.log(
            LogRecord(
                command: command, row: row, verdict: verdict, effectLag: effectLag, file: file,
                details: ["note": note]))
    }

    /// Runs a subcommand and, if it ends in an error before giving `row` a verdict, records one.
    /// Without it the table would keep the verdict of an earlier run that worked.
    func recordingFailure(
        _ row: String, _ command: String, _ body: (Session) throws(CommandError) -> Void
    ) throws(CommandError) {
        var recorded = false
        var session = self
        session.environment.log = { [log = environment.log] record in
            if record.row == row, record.verdict != nil { recorded = true }
            log(record)
        }
        do throws(CommandError) {
            try body(session)
        } catch {
            if !recorded { verdict(row, command, .ask, "failed: \(error.note)") }
            throw error
        }
    }

    /// A time that belongs to a row without being a verdict.
    func record(lag: Duration?, row: String, command: String) {
        guard let lag else { return }
        environment.log(LogRecord(command: command, row: row, effectLag: lag))
    }

    /// The frontmost app before and after `body`.
    func focused<T>(_ body: () throws(CommandError) -> T) throws(CommandError) -> (value: T, focus: FocusChange) {
        let probe = FocusProbe(read: environment.frontmost)
        let around = probe.around { () -> Result<T, CommandError> in
            Result { () throws(CommandError) in try body() }
        }
        return (try around.value.get(), around.focus)
    }

    /// Row 11. A command sent while PowerPoint was in front says nothing about it, and one with no
    /// visible effect does not show that PowerPoint obeys from the background.
    func recordFocus(_ command: String, _ events: [(focus: FocusChange, effect: Bool)]) {
        guard let pid = environment.appPID() else { return }
        let tested = events.filter {
            $0.focus.before != nil && $0.focus.after != nil && $0.focus.before?.pid != pid
        }
        guard !tested.isEmpty else {
            print("focus: not tested (PowerPoint was in front, or the front app is unknown)")
            return
        }
        if tested.contains(where: { $0.focus.after?.pid == pid }) {
            print("focus: PowerPoint came to the front")
            verdict(RowID.focus, command, .no, "PowerPoint came to the front")
        } else if !tested.contains(where: \.effect) {
            print("focus: PowerPoint stayed behind, but no effect was seen")
            verdict(RowID.focus, command, .ask, "PowerPoint stayed behind, but no effect was seen")
        } else {
            print("focus: PowerPoint stayed behind")
            verdict(RowID.focus, command, .works, "PowerPoint stayed behind")
        }
    }
}
