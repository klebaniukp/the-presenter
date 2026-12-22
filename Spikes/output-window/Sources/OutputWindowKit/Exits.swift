import Foundation

/// How long a window may stay up. There is no value for "no limit".
public struct TimeLimit: Equatable, Sendable {
    public static let allowed = 5...300
    public static let standard = TimeLimit(checked: 60)
    public let seconds: Int

    private init(checked: Int) { seconds = checked }

    /// Nil outside `allowed`.
    public init?(seconds: Int) {
        guard Self.allowed.contains(seconds) else { return nil }
        self.init(checked: seconds)
    }
}

/// Why the window closes.
public enum CloseCause: Equatable, Sendable {
    case exit(Exit)
    /// SIGTERM: not one of the exits that row 0 proves.
    case terminated
    /// The command is done.
    case finished

    init?(signal: Int32) {
        switch signal {
        case SIGINT: self = .exit(.controlC)
        case SIGHUP: self = .exit(.hangup)
        case SIGTERM: self = .terminated
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .exit(let exit): exit.rawValue
        case .terminated: "terminate signal"
        case .finished: "end of the command"
        }
    }
}

/// What the tool does with each signal while a window can be up.
public enum SignalRules {
    /// Closes the window: `CloseCause` knows each of them.
    public static let handled = [SIGINT, SIGTERM, SIGHUP]
    /// Would stop the process with its window on screen and every exit dead: Control-Z, background output.
    public static let ignored = [SIGTSTP, SIGTTIN, SIGTTOU]
    /// Control-\ and crashes: back to the default action, which ends the process at once. In a terminal,
    /// Swift's crash reporter has taken these over. It stops every thread, and with them every exit, and
    /// waits 30 s for a key, or without end once space is pressed.
    public static let endAtOnce = [SIGQUIT, SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE]
}

/// Seconds on two clocks. `wall` is the time of day, `steady` cannot be set and runs on during sleep.
public protocol SpikeClock: Sendable {
    var wall: Double { get }
    var steady: Double { get }
    func sleep(_ seconds: Double) async
}

/// The parts of the system the exits are made of.
public protocol ExitSources: Sendable {
    /// False: the key could not be registered.
    @MainActor func registerHotKey(_ action: @escaping @Sendable () -> Void) -> Bool
    /// Applies `SignalRules`. Calls `action` with the number of a handled signal, never on the main thread.
    @MainActor func watchSignals(_ action: @escaping @Sendable (Int32) -> Void)
    /// Calls `tick` about ten times a second, never on the main thread, until the process ends.
    @MainActor func startTimer(_ tick: @escaping @Sendable () -> Void)
    func onMain(_ action: @escaping @MainActor @Sendable () -> Void)
    /// `_exit`: ends the process at once, whatever its threads are doing.
    func exitProcess()
}

public struct HotKeyUnavailable: Error {}

/// Decides when the window has to go. Every exit is a `request`; the first one counts, and the main
/// thread closes the window. If it does not, `tick`, which runs on a background thread, ends the process.
/// It stays armed after the window has closed, so the process itself cannot hang either.
///
/// Unchecked: `state` is only touched under `lock`, which is never held while calling out.
public final class ExitGuard: @unchecked Sendable {
    /// Seconds the main thread gets to close the window after a request, and after the time limit.
    static let grace = 1.0
    static let timeGrace = 2.0
    /// Seconds the log may take before the process ends without it.
    static let logPatience = 0.25

    private struct State {
        var close: (@MainActor @Sendable () -> Void)?
        var started: (wall: Double, steady: Double)?
        var requested: (cause: CloseCause, at: Double)?
        var forced = false
    }

    private let limit: TimeLimit
    private let clock: any SpikeClock
    private let sources: any ExitSources
    private let logStuck: @Sendable () -> Void
    private let lock = NSLock()
    private var state = State()

    init(
        limit: TimeLimit, clock: any SpikeClock, sources: any ExitSources, logStuck: @escaping @Sendable () -> Void
    ) {
        self.limit = limit
        self.clock = clock
        self.sources = sources
        self.logStuck = logStuck
    }

    /// Installs every exit that needs no window. Throws if the hot key is not available; the others
    /// are running by then.
    @MainActor func arm(close: @escaping @MainActor @Sendable () -> Void) throws(HotKeyUnavailable) {
        lock.withLock { state.close = close }
        sources.watchSignals { [self] signal in
            if let cause = CloseCause(signal: signal) { request(cause) }
        }
        sources.startTimer { [self] in tick() }
        guard sources.registerHotKey({ [self] in request(.exit(.key)) }) else { throw HotKeyUnavailable() }
    }

    /// Starts the time limit; called before the window can be ordered in. Later calls change nothing.
    func startLimit() {
        let now = (clock.wall, clock.steady)
        lock.withLock { if state.started == nil { state.started = now } }
    }

    var requested: CloseCause? { lock.withLock { state.requested?.cause } }

    /// Seconds left before the time limit, rounded up.
    var remaining: Int {
        max(0, Int((Double(limit.seconds) - elapsed(since: lock.withLock { state.started })).rounded(.up)))
    }

    func request(_ cause: CloseCause) {
        let now = clock.steady
        let close = lock.withLock { () -> (@MainActor @Sendable () -> Void)? in
            guard state.requested == nil else { return nil }
            state.requested = (cause, now)
            return state.close
        }
        if let close { sources.onMain(close) }
    }

    func tick() {
        let started = lock.withLock { state.started }
        if elapsed(since: started) >= Double(limit.seconds) { request(.exit(.time)) }
        let now = clock.steady
        let force = lock.withLock {
            guard !state.forced, let requested = state.requested else { return false }
            let grace = requested.cause == .exit(.time) ? Self.timeGrace : Self.grace
            state.forced = now - requested.at >= grace
            return state.forced
        }
        guard force else { return }
        // On another thread and with a time limit: the main thread may be stuck inside the log.
        let logged = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async { [logStuck] in
            logStuck()
            logged.signal()
        }
        _ = logged.wait(timeout: .now() + Self.logPatience)
        sources.exitProcess()
    }

    /// The larger of the two clocks, so that setting the time of day back cannot extend the limit.
    private func elapsed(since started: (wall: Double, steady: Double)?) -> Double {
        guard let started else { return 0 }
        return max(clock.wall - started.wall, clock.steady - started.steady)
    }
}
