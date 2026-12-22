import Carbon
import Foundation
import OutputWindowKit

struct SystemClock: SpikeClock {
    private let origin = ContinuousClock.now

    var wall: Double { Date().timeIntervalSince1970 }

    /// `ContinuousClock` runs on while the Mac sleeps.
    var steady: Double {
        let (seconds, attoseconds) = origin.duration(to: .now).components
        return Double(seconds) + Double(attoseconds) * 1e-18
    }

    func sleep(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
}

private let handleHotKey: EventHandlerUPP = { _, _, _ in
    MainActor.assumeIsolated { SystemExits.hotKeyAction?() }
    return noErr
}

/// The real exits. What they need stays alive in static variables until the process ends.
struct SystemExits: ExitSources {
    @MainActor fileprivate static var hotKeyAction: (@Sendable () -> Void)?
    @MainActor private static var hotKey: EventHotKeyRef?
    @MainActor private static var sources: [any DispatchSourceProtocol] = []

    /// Control-Option-Command-Q, whatever app is in front. Needs no permission.
    func registerHotKey(_ action: @escaping @Sendable () -> Void) -> Bool {
        Self.hotKeyAction = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        guard InstallEventHandler(GetEventDispatcherTarget(), handleHotKey, 1, &pressed, nil, nil) == noErr else {
            return false
        }
        let id = EventHotKeyID(signature: 0x5334_5350, id: 1)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_Q), UInt32(controlKey | optionKey | cmdKey), id, GetEventDispatcherTarget(), 0,
            &Self.hotKey)
        return status == noErr && Self.hotKey != nil
    }

    func watchSignals(_ action: @escaping @Sendable (Int32) -> Void) {
        // The Swift runtime installs its crash handlers once, when it is loaded, and for the whole process,
        // so they do not come back after this.
        for number in SignalRules.endAtOnce { signal(number, SIG_DFL) }
        for number in SignalRules.ignored { signal(number, SIG_IGN) }
        let queue = DispatchQueue(label: "output-spike.signals", qos: .userInteractive)
        for number in SignalRules.handled {
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            // `@Sendable`: otherwise the closure belongs to the main actor, but it runs on `queue`.
            source.setEventHandler { @Sendable in action(number) }
            source.resume()
            Self.sources.append(source)
            // Only now: the default action ends the process, which is a safe way out until here.
            signal(number, SIG_IGN)
        }
    }

    /// Whether crashes and Control-\ end the process at once after `watchSignals`, read back from the
    /// system. Takes these signals over first, as Swift's crash reporter does in a terminal only.
    @MainActor static func crashesEndAtOnce() -> Bool {
        for number in SignalRules.endAtOnce { signal(number) { _ in _exit(1) } }
        SystemExits().watchSignals { _ in _exit(1) }
        return SignalRules.endAtOnce.allSatisfy { number in
            var now = sigaction()
            return sigaction(number, nil, &now) == 0
                && unsafeBitCast(now.__sigaction_u.__sa_handler, to: Int.self) == 0
        }
    }

    func startTimer(_ tick: @escaping @Sendable () -> Void) {
        let queue = DispatchQueue(label: "output-spike.watchdog", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(10))
        timer.setEventHandler(handler: tick)
        timer.resume()
        Self.sources.append(timer)
    }

    func onMain(_ action: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { action() }
    }

    func exitProcess() { _exit(1) }
}
