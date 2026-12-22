import Foundation

// The ways out of a run. They are armed before any device is opened, and nothing disarms them.

/// How long devices may stay open. There is no value for "no limit".
public struct TimeLimit: Equatable, Sendable {
    public static let allowed = RunOptions.allowedSeconds
    public static let standard = TimeLimit(checked: RunOptions.standardSeconds)
    public let seconds: Int

    private init(checked: Int) { seconds = checked }

    /// Nil outside `allowed`.
    public init?(seconds: Int) {
        guard Self.allowed.contains(seconds) else { return nil }
        self.init(checked: seconds)
    }
}

/// Why a run ends.
public enum EndCause: Equatable, Sendable {
    case exit(Exit)
    /// The proven keyboard is gone.
    case keyboardLost
    /// The command is done.
    case finished
    case refused(Refusal)
    /// Input Monitoring was refused at an open, although it was there when the command started.
    case notPermitted
    case failed(String)

    init?(signal: Int32) {
        switch signal {
        case SIGINT: self = .exit(.controlC)
        case SIGTERM: self = .exit(.terminate)
        case SIGHUP: self = .exit(.hangup)
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .exit(let exit): "exit \(exit.rawValue)"
        case .keyboardLost: "the proven keyboard is gone"
        case .finished: "done"
        case .refused(let refusal): "refused: \(refusal.rawValue)"
        case .notPermitted: "Input Monitoring was refused"
        case .failed(let why): why
        }
    }
}

/// What the tool does with each signal.
public enum SignalRules {
    /// Release and end: `EndCause` knows each of them.
    public static let handled = [SIGINT, SIGTERM, SIGHUP]
    /// Would stop the process with its seize in force and every exit dead: Control-Z, background output.
    public static let ignored = [SIGTSTP, SIGTTIN, SIGTTOU]
    /// Control-\ and crashes: back to the default action, which ends the process at once. In a terminal,
    /// Swift's crash reporter has taken these over. It stops every thread, and with them every exit, and
    /// waits 30 s for a key.
    public static let endAtOnce = [SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE]
}

/// Seconds on three clocks. `wall` is the time of day; `steady` cannot be set and runs on while the Mac
/// sleeps; `awake` cannot be set and stands still while it sleeps.
public protocol SpikeClock: Sendable {
    var wall: Double { get }
    var steady: Double { get }
    var awake: Double { get }
}

/// The threads that must not get stuck while a device is open. `tap` only in a run with an event tap.
public enum Watched: String, CaseIterable, Sendable { case main, capture, tap }

/// The parts of the system the exits are made of.
public protocol ExitSources: Sendable {
    /// Applies `SignalRules`. Calls `action` with the number of a handled signal, on its own queue.
    func watchSignals(_ action: @escaping @Sendable (Int32) -> Void)
    /// Calls `tick` about ten times a second, on its own queue, until the process ends.
    func startTimer(_ tick: @escaping @Sendable () -> Void)
    /// Calls `beat` every 250 ms on that thread, until the process ends.
    func startBeats(of thread: Watched, _ beat: @escaping @Sendable () -> Void)
    /// Runs `action` on the capture queue, where every device is opened and closed, after `seconds`.
    func onCapture(after seconds: Double, _ action: @escaping @Sendable () -> Void)
    /// `_exit`: ends the process at once, whatever its threads are doing.
    func exitProcess()
}

/// Decides when the devices have to be let go. Every way out is a `request`; the first one counts, and
/// the capture queue releases. If it does not, `tick`, on a thread of its own, ends the process, and the
/// kernel then releases. An `ExitGuard` only exists armed, with a time limit running.
///
/// Unchecked: `state` is only touched under `lock`, which is never held while calling out.
public final class ExitGuard: @unchecked Sendable {
    /// Seconds a watched thread may be silent.
    static let silence = 2.0
    /// Seconds the release may take.
    static let releaseGrace = 1.0
    /// Seconds after the release until the process has to be gone.
    static let finishGrace = 5.0
    /// Seconds the log may take before the process ends without it.
    static let logPatience = 0.25

    private struct State {
        var limit: TimeLimit
        var started: (wall: Double, steady: Double)
        var measuring = false
        var beats: [Watched: Double]
        var requested: (cause: EndCause, at: Double)?
        var releasedAt: Double?
        var forced = false
    }

    private let clock: any SpikeClock
    private let sources: any ExitSources
    private let release: @Sendable () -> Void
    private let logStuck: @Sendable () -> Void
    private let lock = NSLock()
    private var state: State

    private init(
        clock: any SpikeClock, sources: any ExitSources, watched: [Watched],
        logStuck: @escaping @Sendable () -> Void, release: @escaping @Sendable () -> Void
    ) {
        self.clock = clock
        self.sources = sources
        self.logStuck = logStuck
        self.release = release
        let now = clock.awake
        state = State(
            limit: .standard, started: (clock.wall, clock.steady),
            beats: Dictionary(uniqueKeysWithValues: watched.map { ($0, now) }))
    }

    /// Installs every exit. The standard limit starts now and covers what comes before the run itself.
    /// `release` runs on the capture queue. `hasTap`: the tap thread is watched too.
    static func armed(
        clock: any SpikeClock, sources: any ExitSources, hasTap: Bool = false,
        logStuck: @escaping @Sendable () -> Void, release: @escaping @Sendable () -> Void
    ) -> ExitGuard {
        let watched: [Watched] = hasTap ? [.main, .capture, .tap] : [.main, .capture]
        let exits = ExitGuard(clock: clock, sources: sources, watched: watched, logStuck: logStuck, release: release)
        sources.watchSignals { signal in
            if let cause = EndCause(signal: signal) { exits.request(cause) }
        }
        sources.startTimer { exits.tick() }
        for thread in watched { sources.startBeats(of: thread) { exits.beat(thread) } }
        return exits
    }

    /// The run itself begins: its own limit replaces the one of the preparation. Works once, so that a
    /// limit is never extended.
    func beginRun(_ limit: TimeLimit) {
        let now = (clock.wall, clock.steady)
        lock.withLock {
            guard !state.measuring else { return }
            state.measuring = true
            state.limit = limit
            state.started = now
        }
    }

    var requested: EndCause? { lock.withLock { state.requested?.cause } }

    /// Seconds left before the time limit, rounded up.
    var remaining: Int {
        let (limit, started) = lock.withLock { (state.limit, state.started) }
        return max(0, Int((Double(limit.seconds) - elapsed(since: started)).rounded(.up)))
    }

    func beat(_ thread: Watched) {
        let now = clock.awake
        lock.withLock { state.beats[thread] = now }
    }

    func request(_ cause: EndCause) {
        let now = clock.awake
        let isFirst = lock.withLock {
            guard state.requested == nil else { return false }
            state.requested = (cause, now)
            return true
        }
        if isFirst { sources.onCapture(after: 0, release) }
    }

    /// Every device is closed.
    func released() {
        let now = clock.awake
        lock.withLock { if state.releasedAt == nil { state.releasedAt = now } }
    }

    func tick() {
        let (limit, started) = lock.withLock { (state.limit, state.started) }
        if elapsed(since: started) >= Double(limit.seconds) { request(.exit(.time)) }
        let now = clock.awake
        let force = lock.withLock { () -> (now: Bool, holding: Bool) in
            guard !state.forced else { return (false, false) }
            if let releasedAt = state.releasedAt {
                state.forced = now - releasedAt >= Self.finishGrace
                return (state.forced, false)
            }
            let isSilent = state.beats.values.contains { now - $0 >= Self.silence }
            let isSlow = state.requested.map { now - $0.at >= Self.releaseGrace } ?? false
            state.forced = isSilent || isSlow
            return (state.forced, true)
        }
        guard force.now else { return }
        if force.holding {
            // On another thread and with a time limit: the stuck thread may be stuck inside the log.
            let logged = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInteractive).async { [logStuck] in
                logStuck()
                logged.signal()
            }
            _ = logged.wait(timeout: .now() + Self.logPatience)
        }
        sources.exitProcess()
    }

    /// The larger of the two clocks, so that setting the time of day back cannot extend the limit.
    private func elapsed(since started: (wall: Double, steady: Double)) -> Double {
        max(clock.wall - started.wall, clock.steady - started.steady)
    }
}
