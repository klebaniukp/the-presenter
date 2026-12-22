import ClickerKit
import Foundation

public struct SystemClock: SpikeClock {
    private let origin = ContinuousClock.now
    private let awakeOrigin = SuspendingClock.now

    public var wall: Double { Date().timeIntervalSince1970 }
    /// `ContinuousClock` runs on while the Mac sleeps, `SuspendingClock` does not.
    public var steady: Double { seconds(origin.duration(to: .now)) }
    public var awake: Double { seconds(awakeOrigin.duration(to: .now)) }

    private func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) * 1e-18
    }
}

/// The real exits. Unchecked: `sources` is only touched under `lock`.
public final class SystemExits: ExitSources, @unchecked Sendable {
    /// Every device is opened, read and closed here. Inactive until the session exists.
    public let capture = DispatchQueue(
        label: "clicker-spike.capture", qos: .userInteractive, attributes: .initiallyInactive)
    private let lock = NSLock()
    /// Kept alive until the process ends.
    private var sources: [any DispatchSourceProtocol] = []
    private var loopOfTap: CFRunLoop?

    /// The run loop of the tap's own thread. Nil in a run without a tap: the thread starts with its beats.
    public var tapLoop: CFRunLoop? { lock.withLock { loopOfTap } }

    /// The first thing `main` does. The Swift runtime installs its crash handlers once, when it is
    /// loaded, so they do not come back after this.
    public static func endCrashesAtOnce() {
        for number in SignalRules.endAtOnce { signal(number, SIG_DFL) }
    }

    public func watchSignals(_ action: @escaping @Sendable (Int32) -> Void) {
        Self.endCrashesAtOnce()
        for number in SignalRules.ignored { signal(number, SIG_IGN) }
        let queue = DispatchQueue(label: "clicker-spike.signals", qos: .userInteractive)
        for number in SignalRules.handled {
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { action(number) }
            source.resume()
            keep(source)
            // Only now: the default action ends the process, which is a safe way out until here.
            signal(number, SIG_IGN)
        }
    }

    public func startTimer(_ tick: @escaping @Sendable () -> Void) {
        let queue = DispatchQueue(label: "clicker-spike.watchdog", qos: .userInteractive)
        repeating(every: .milliseconds(100), on: queue, tick)
    }

    public func startBeats(of thread: Watched, _ beat: @escaping @Sendable () -> Void) {
        switch thread {
        case .main: repeating(every: .milliseconds(250), on: .main, beat)
        case .capture: repeating(every: .milliseconds(250), on: capture, beat)
        case .tap: startTapThread(beat)
        }
    }

    /// Returns once its run loop can take a tap. The timer keeps the loop running until the process ends.
    private func startTapThread(_ beat: @escaping @Sendable () -> Void) {
        let isReady = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 0.25, 0, 0) { _ in beat() }
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .commonModes)
            let loop = CFRunLoopGetCurrent()
            lock.withLock { loopOfTap = loop }
            isReady.signal()
            while true { CFRunLoopRun() }
        }
        thread.name = "clicker-spike.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        isReady.wait()
    }

    public func onCapture(after seconds: Double, _ action: @escaping @Sendable () -> Void) {
        if seconds > 0 {
            capture.asyncAfter(deadline: .now() + seconds, execute: action)
        } else {
            capture.async(execute: action)
        }
    }

    public func exitProcess() { _exit(1) }

    func repeating(
        every interval: DispatchTimeInterval, on queue: DispatchQueue, _ action: @escaping @Sendable () -> Void
    ) {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(10))
        timer.setEventHandler(handler: action)
        timer.resume()
        keep(timer)
    }

    func keep(_ source: any DispatchSourceProtocol) { lock.withLock { sources.append(source) } }

    /// The signals whose handling is not what `SignalRules` says, read back from the system after
    /// `watchSignals`. Takes the crash signals over first, as Swift's crash reporter does in a terminal.
    public static func signalsNotAsRuled() -> [Int32] {
        for number in SignalRules.endAtOnce { signal(number) { _ in _exit(1) } }
        let exits = SystemExits()
        // An inactive queue must not be released.
        exits.capture.activate()
        exits.watchSignals { _ in _exit(1) }
        func handler(_ number: Int32) -> Int? {
            var now = sigaction()
            guard sigaction(number, nil, &now) == 0 else { return nil }
            return unsafeBitCast(now.__sigaction_u.__sa_handler, to: Int.self)
        }
        let (standard, ignore) = (0, 1)
        return withExtendedLifetime(exits) {
            SignalRules.endAtOnce.filter { handler($0) != standard }
                + (SignalRules.ignored + SignalRules.handled).filter { handler($0) != ignore }
        }
    }
}
