import Foundation

// The event tap: which key events belong to the clicker, and what may be done with them. An event names no
// device, so the only evidence is a report of the clicker at the same moment.

// MARK: Leave to discard

/// Leave to create a tap that can discard events. Only the guard's own answer makes one.
public struct SwallowPermit: Equatable, Sendable {
    /// The interfaces whose keys may be swallowed.
    public let interfaces: [UInt64]

    private init(_ captured: [Interface]) { interfaces = captured.map(\.registryID) }

    static func granted(
        profile: Profile, all: [Interface], proof: GroupKey?, confirmed: Confirmation
    ) throws(Refusal) -> SwallowPermit {
        SwallowPermit(try mayCapture(profile: profile, all: all, proof: proof, confirmed: confirmed))
    }
}

public enum TapRequest: Equatable, Sendable {
    case listening
    case swallowing(SwallowPermit)

    var mayDiscard: Bool { if case .swallowing = self { true } else { false } }
}

/// The option to create a tap with. `discarding`: the system's option for a tap that can discard events.
public func tapOption<Option>(_ request: TapRequest, listening: Option, discarding: Option) -> Option {
    request.mayDiscard ? discarding : listening
}

/// The one tap of a run. Created and removed on the capture queue; its callback has a thread of its own.
public protocol EventTapping: Sendable {
    /// False: there is no tap. `watcher` decides on every key event. `disabled` is called when the system
    /// has disabled the tap, on any thread; it is never enabled again.
    func create(_ request: TapRequest, _ watcher: TapWatcher, disabled: @escaping @Sendable (String) -> Void) -> Bool
    /// Disables and removes it. Harmless without a tap.
    func remove()
    /// Whether the system lists it as a tap of this process, enabled and as requested.
    func isListed() -> Bool
}

// MARK: Reading an event

/// The virtual key code of a keyboard usage (HIToolbox, `Events.h`). Media keys have none.
private let keyCodes: [UInt32: Int] = [
    0x4B: 0x74, 0x4E: 0x79, 0x50: 0x7B, 0x4F: 0x7C, 0x51: 0x7D, 0x52: 0x7E, 0x05: 0x0B, 0x37: 0x2F, 0x3E: 0x60,
    0x29: 0x35, 0x2B: 0x30, 0x2C: 0x31, 0x28: 0x24,
]

func keyCode(of usage: Usage) -> Int? { usage.page == Usage.keyboardPage ? keyCodes[usage.id] : nil }

/// A key down or up as the tap gets it.
public struct TapEvent: Equatable, Sendable {
    public let keyCode: Int
    public let edge: Edge
    /// The system repeats a key that is held.
    public let isRepeat: Bool
    public let modifiers: Set<UInt32>
    /// Seconds on the mach clock, as for the reports of a device. Nil: its unit is not clear.
    public let at: Double?

    public init(keyCode: Int, edge: Edge, isRepeat: Bool, modifiers: Set<UInt32>, at: Double?) {
        self.keyCode = keyCode
        self.edge = edge
        self.isRepeat = isRepeat
        self.modifiers = modifiers
        self.at = at
    }
}

/// The modifier usages (E0 to E7) in the flags of an event. Without a bit for the side, it is the left one.
public func modifierUsages(flags: UInt64) -> Set<UInt32> {
    // The bit for either side, then left and right, as in `IOLLEvent.h`.
    let kinds: [(either: UInt64, left: UInt64, right: UInt64, usage: UInt32)] = [
        (0x40000, 0x1, 0x2000, 0xE0), (0x20000, 0x2, 0x4, 0xE1), (0x80000, 0x20, 0x40, 0xE2),
        (0x100000, 0x8, 0x10, 0xE3),
    ]
    var usages: Set<UInt32> = []
    for kind in kinds {
        let isRight = flags & kind.right != 0
        if isRight { usages.insert(kind.usage + 4) }
        if flags & kind.left != 0 || (flags & kind.either != 0 && !isRight) { usages.insert(kind.usage) }
    }
    return usages
}

/// The timestamp of an event in seconds on the mach clock. The header says "roughly, nanoseconds since
/// startup", which leaves open whether it is ticks; whichever lies within the last seconds is meant. Nil if
/// neither does: such an event matches nothing.
public func eventSeconds(_ timestamp: UInt64, nowTicks: UInt64, numer: UInt32, denom: UInt32) -> Double? {
    let secondsPerTick = Double(numer) / Double(denom) / 1e9
    let now = Double(nowTicks) * secondsPerTick
    return [Double(timestamp) / 1e9, Double(timestamp) * secondsPerTick].first { (-0.1...5).contains(now - $0) }
}

// MARK: The rule

public enum TapDecision: Equatable, Sendable { case swallow, pass, wait }

/// Pairs events with the reports of the clicker and of the proven keyboard.
///
/// Every swallowed event uses up one report of the clicker: same key, same edge, within `window`. A report of
/// the keyboard claims an event in the same way, and the nearer one wins, on a tie the keyboard. So of the
/// same key pressed on both at once, one event always goes through.
public struct TapMatcher: Sendable {
    static let window = 0.05
    /// How long reports are kept, in seconds.
    static let keeps = 1.0

    private struct Slot: Hashable {
        let keyCode: Int
        let edge: Edge
    }
    private struct Report {
        let isClicker: Bool
        let modifiers: Set<UInt32>
        let at: Double
    }

    private let learned: [Chord: Int]
    private let learnedCodes: Set<Int>
    private var unused: [Slot: [Report]] = [:]
    /// Events that went through before any report for them had come.
    private var unexplained: [Slot: [Double]] = [:]
    /// Keys whose down was swallowed last: only their up may be. Otherwise a key would stay down.
    private var swallowedDowns: Set<Int> = []
    /// Event minus report, in milliseconds, for each pair of the clicker.
    private(set) var gaps: [Double] = []

    /// When the clicker held a key down, for the last second. `up` nil: it still does.
    private var presses: [Int: [(down: Double, up: Double?)]] = [:]
    /// Downs that went through without a report while the clicker pressed the same key. They may be its own:
    /// one press can make two events.
    private(set) var nearClicker = 0
    /// The longest press of a learned key by the clicker's reports, in seconds.
    private(set) var longestHold = 0.0

    public init(learned chords: some Sequence<Chord>) {
        learned = Dictionary(
            chords.compactMap { chord in keyCode(of: chord.usage).map { (chord, $0) } }, uniquingKeysWith: { $1 })
        learnedCodes = Set(learned.values)
    }

    func knows(keyCode: Int) -> Bool { learnedCodes.contains(keyCode) }

    /// A report of the clicker.
    public mutating func hid(_ chord: Chord, _ edge: Edge, at time: Double) {
        guard let code = learned[chord] else { return }
        press(code, edge, at: time)
        add(Report(isClicker: true, modifiers: chord.modifiers, at: time), to: Slot(keyCode: code, edge: edge))
    }

    /// A chord of the clicker that was not learned. It swallows nothing, but its event is the clicker's.
    mutating func unlearned(_ chord: Chord, _ edge: Edge, at time: Double) {
        guard let code = keyCode(of: chord.usage), knows(keyCode: code) else { return }
        press(code, edge, at: time)
    }

    private mutating func press(_ code: Int, _ edge: Edge, at time: Double) {
        var recent = (presses[code] ?? []).filter { $0.up ?? .infinity > time - Self.keeps }
        if edge == .down {
            recent.append((time, nil))
            let gone = unexplained[Slot(keyCode: code, edge: .down)] ?? []
            nearClicker += gone.count { abs($0 - time) <= Self.window }
        } else if let last = recent.indices.last, recent[last].up == nil {
            recent[last].up = time
            longestHold = max(longestHold, time - recent[last].down)
        }
        presses[code] = recent
    }

    /// A report of the proven keyboard.
    public mutating func keyboard(_ chord: Chord, _ edge: Edge, at time: Double) {
        guard let code = keyCode(of: chord.usage), knows(keyCode: code) else { return }
        add(Report(isClicker: false, modifiers: chord.modifiers, at: time), to: Slot(keyCode: code, edge: edge))
    }

    /// `wait`: no report yet. Ask again when one has come, or say `letThrough`.
    public mutating func event(
        keyCode: Int, _ edge: Edge, modifiers: Set<UInt32>, at time: Double
    ) -> TapDecision {
        guard knows(keyCode: keyCode) else { return .pass }
        let slot = Slot(keyCode: keyCode, edge: edge)
        let reports = unused[slot] ?? []
        let near = reports.indices.filter { abs(time - reports[$0].at) <= Self.window }
        let best = near.min { one, other in
            let (first, second) = (abs(time - reports[one].at), abs(time - reports[other].at))
            return first == second ? !reports[one].isClicker && reports[other].isClicker : first < second
        }
        guard let best else { return .wait }
        let report = reports[best]
        unused[slot]?.remove(at: best)
        guard report.isClicker else { return .pass }
        gaps.append((time - report.at) * 1000)
        let isDownOrFollowsOne = edge == .down || swallowedDowns.contains(keyCode)
        guard modifiers.isSubset(of: report.modifiers), isDownOrFollowsOne else {
            swallowedDowns.remove(keyCode)
            return .pass
        }
        if edge == .down { swallowedDowns.insert(keyCode) } else { swallowedDowns.remove(keyCode) }
        return .swallow
    }

    /// The other apps have seen this key go down or repeat, so its up must reach them too.
    /// True: its down was swallowed.
    @discardableResult mutating func seen(keyCode: Int) -> Bool { swallowedDowns.remove(keyCode) != nil }

    /// The event went through without a report. One that comes later belongs to it and swallows nothing.
    public mutating func letThrough(keyCode: Int, _ edge: Edge, at time: Double) {
        guard knows(keyCode: keyCode) else { return }
        swallowedDowns.remove(keyCode)
        let isNear = (presses[keyCode] ?? []).contains {
            time >= $0.down - Self.window && time <= ($0.up ?? .infinity) + Self.window
        }
        if edge == .down, isNear { nearClicker += 1 }
        let slot = Slot(keyCode: keyCode, edge: edge)
        unexplained[slot] = (unexplained[slot] ?? []).filter { $0 > time - Self.keeps } + [time]
    }

    private mutating func add(_ report: Report, to slot: Slot) {
        let gone = unexplained[slot] ?? []
        let nearest = gone.indices.min { abs(gone[$0] - report.at) < abs(gone[$1] - report.at) }
        if let nearest, abs(gone[nearest] - report.at) <= Self.window {
            unexplained[slot]?.remove(at: nearest)
            if report.isClicker { gaps.append((gone[nearest] - report.at) * 1000) }
            return
        }
        unused[slot] = (unused[slot] ?? []).filter { $0.at > report.at - Self.keeps } + [report]
    }
}

// MARK: The callback's half

/// What the callback asks for every key event. Counts, and never says or stores which key it was.
///
/// Unchecked: everything is touched under `lock`, which is never held while waiting.
public final class TapWatcher: @unchecked Sendable {
    /// Seconds after its timestamp that an event may be held back for a report. Then it goes through. Counted
    /// from the timestamp, so that the waits of several events cannot add up.
    static let patience = 0.02

    struct Counts: Equatable {
        /// Every key down, and those of a learned key.
        var allDowns = 0
        var learnedDowns = 0
        /// Learned downs, without what the system repeats while a key is held.
        var swallowed = 0
        var letThrough = 0
        var repeats = 0
        /// Holds of the clicker that leaked: a repeat of a key whose down was swallowed. One per hold.
        var heldLeaks = 0
        /// Learned downs that went through and may be the clicker's.
        var nearClicker = 0
        /// In seconds.
        var longestHold = 0.0
        /// Learned downs of the clicker by its reports.
        var clickerDowns = 0
    }

    private let mayDiscard: Bool
    private let uptime: @Sendable () -> Double
    private let pause: (@Sendable (Double) -> Void)?
    private let lock = NSLock()
    /// A report came, or the tap is being removed.
    private let news = DispatchSemaphore(value: 0)
    private var matcher: TapMatcher
    private var counted = Counts()
    private var isWaiting = false
    private var isStopped = false

    /// `uptime`: the mach clock in seconds, as in `TapEvent`. It and `pause` are only given in tests.
    init(
        _ request: TapRequest, learned: some Sequence<Chord>,
        uptime: @escaping @Sendable () -> Double = { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 },
        pause: (@Sendable (Double) -> Void)? = nil
    ) {
        mayDiscard = request.mayDiscard
        matcher = TapMatcher(learned: learned)
        self.uptime = uptime
        self.pause = pause
    }

    var counts: Counts {
        lock.withLock {
            var counts = counted
            counts.nearClicker += matcher.nearClicker
            counts.longestHold = matcher.longestHold
            return counts
        }
    }
    var gaps: [Double] { lock.withLock { matcher.gaps } }

    func clicker(_ chord: Chord, _ edge: Edge, at time: Double) {
        report {
            if edge == .down { counted.clickerDowns += 1 }
            matcher.hid(chord, edge, at: time)
        }
    }

    func clickerUnlearned(_ chord: Chord, _ edge: Edge, at time: Double) {
        report { matcher.unlearned(chord, edge, at: time) }
    }

    func keyboard(_ chord: Chord, _ edge: Edge, at time: Double) { report { matcher.keyboard(chord, edge, at: time) } }

    private func report(_ change: () -> Void) {
        lock.withLock {
            guard !isStopped else { return }
            change()
            if isWaiting { news.signal() }
        }
    }

    /// From now on every event goes through, also one that is waiting, and nothing is counted.
    func stop() {
        lock.withLock {
            isStopped = true
            if isWaiting { news.signal() }
        }
    }

    /// Whether the event goes on to the other apps. Always true without a permit to swallow.
    public func passes(_ event: TapEvent) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped else { return true }
        let isDown = event.edge == .down
        if isDown { counted.allDowns += 1 }
        guard matcher.knows(keyCode: event.keyCode) else { return true }
        if isDown { counted.learnedDowns += 1 }
        // The device sends no report for a repeat, so there is nothing to match it with.
        if event.isRepeat {
            counted.repeats += 1
            // A tap that only listens has swallowed nothing.
            if matcher.seen(keyCode: event.keyCode), mayDiscard { counted.heldLeaks += 1 }
            return true
        }
        let decision = decide(event)
        if mayDiscard, !isStopped, decision == .swallow {
            if isDown { counted.swallowed += 1 }
            return false
        }
        if isDown, !isStopped { counted.letThrough += 1 }
        return true
    }

    /// With `lock` held, which is let go while waiting.
    private func decide(_ event: TapEvent) -> TapDecision {
        guard let time = event.at else {
            matcher.seen(keyCode: event.keyCode)
            // It may be the clicker's.
            if event.edge == .down { counted.nearClicker += 1 }
            return .pass
        }
        let ask = { [self] in matcher.event(keyCode: event.keyCode, event.edge, modifiers: event.modifiers, at: time) }
        var decision = ask()
        let deadline = min(uptime(), time) + Self.patience
        while decision == .wait, mayDiscard, !isStopped {
            let left = deadline - uptime()
            guard left > 0 else { break }
            isWaiting = true
            lock.unlock()
            if let pause { pause(left) } else { _ = news.wait(timeout: .now() + left) }
            lock.lock()
            isWaiting = false
            decision = ask()
        }
        guard decision == .wait else { return decision }
        matcher.letThrough(keyCode: event.keyCode, event.edge, at: time)
        return .pass
    }
}

extension Record {
    /// Learned key downs of the clicker by its reports, and by the tap: discarded and let through (row 10).
    static let clickerDownsKey = "clickerDowns"
    static let swallowedKey = "swallowed"
    static let letThroughKey = "letThrough"
    /// Learned events the system made while a key was held. The tap lets them through (row 10).
    static let repeatsKey = "repeats"
    /// Event minus report of the clicker, in milliseconds, by size (row 10).
    static let medianGapMsKey = "medianGapMs"
    static let maxGapMsKey = "maxGapMs"
}
