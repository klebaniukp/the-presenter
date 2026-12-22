import CoreGraphics

/// Proof that `OutputSession` allowed the window. Nothing else can make one, so nothing else can call
/// `OutputWindow.orderFront`.
public struct ShowPermit {
    fileprivate init() {}
}

/// The test window. Bounds are in the coordinates of `Display.bounds`.
@MainActor
public protocol OutputWindow: AnyObject {
    var id: Int { get }
    func setFrame(_ bounds: CGRect)
    func setLevel(_ level: Int)
    func setAlpha(_ alpha: Double, over seconds: Double)
    func setCountdown(_ seconds: Int)
    func orderFront(_ permit: ShowPermit)
    func orderOut()
    func close()
}

/// What is connected and on screen now.
@MainActor
public protocol Desktop {
    func displays() -> [Display]
    func windows() -> [Window]
    func frontmostPID() -> Int?
}

public enum Policy: String, CaseIterable, Sendable {
    case accessory, regular
}

public enum SessionRefusal: Error, Equatable {
    case unsafe(Refusal)
    /// Lines of row 0 that do not pass yet.
    case exitsNotProven([String])
}

/// The row 0 lines that must pass before a measuring command may show its window [C3].
public func unprovenExits(policy: Policy, records: [Record]) -> [String] {
    exitConditions
        .filter { $0.hasPrefix("accessory/") || policy == .regular }
        .filter { name in
            let verdict = verdict(row: "0", condition: Condition(name: name), records: records)
            return verdict != .works && verdict != .caveat
        }
}

public enum DisplaySignal: String, Sendable {
    case callback, notification, wake, sampling
}

/// Owns the test window: the only place that can put it on screen. Order: refusals, exits, window.
@MainActor
public final class OutputSession {
    public enum Purpose {
        case safety
        case measuring(Policy, records: [Record])
    }

    public enum Size {
        case full
        case centered(CGSize)
        /// Bottom right, 40 points from both edges: 960 × 540, or half the display in a direction where
        /// that is smaller [C7].
        case corner
    }

    /// Everything the session needs from outside.
    public struct Surroundings {
        let desktop: any Desktop
        let clock: any SpikeClock
        let sources: any ExitSources
        /// Makes the window without showing it. The argument is to be called on a double-click.
        let makeWindow: @MainActor (@escaping @Sendable () -> Void) -> any OutputWindow

        public init(
            desktop: any Desktop, clock: any SpikeClock, sources: any ExitSources,
            makeWindow: @escaping @MainActor (@escaping @Sendable () -> Void) -> any OutputWindow
        ) {
            self.desktop = desktop
            self.clock = clock
            self.sources = sources
            self.makeWindow = makeWindow
        }
    }

    public let run: Run
    public let desktop: any Desktop
    public let clock: any SpikeClock
    public let target: String
    /// The target as it was when the command started.
    public let startDisplay: Display
    private let size: Size
    let terminalPID: Int?
    private let makeWindow: @MainActor (@escaping @Sendable () -> Void) -> any OutputWindow
    private let exits: ExitGuard

    private var window: (any OutputWindow)?
    private(set) var isClosed = false
    public private(set) var current: Placement
    /// Whether the command wants the window on screen; the placement can still keep it hidden.
    private var wanted = false
    private(set) var level = 0
    private(set) var placementChanges = 0
    /// When the placement last changed.
    private(set) var changedAt: Double?
    /// When a display was added while the window was hidden; the time the window came back otherwise.
    private(set) var returnedAt: Double?

    /// Refuses first, then arms the exits. Throws `SessionRefusal` or `HotKeyUnavailable`; no window
    /// exists in either case. `makeRun` is called after the refusals, so a refused command leaves no run.
    public init(
        target: String, limit: TimeLimit, purpose: Purpose, size: Size = .full, terminalPID: Int?,
        surroundings: Surroundings, makeRun: () throws -> Run
    ) throws {
        desktop = surroundings.desktop
        let display = try Self.checked(target: target, desktop: desktop, terminalPID: terminalPID)
        if case .measuring(let policy, let records) = purpose {
            let missing = unprovenExits(policy: policy, records: records)
            guard missing.isEmpty else { throw SessionRefusal.exitsNotProven(missing) }
        }
        self.target = target
        self.size = size
        self.terminalPID = terminalPID
        clock = surroundings.clock
        makeWindow = surroundings.makeWindow
        startDisplay = display
        current = .show(on: display)
        run = try makeRun()
        let (sink, row, condition) = (run.sink, run.rows[0], run.condition)
        exits = ExitGuard(limit: limit, clock: clock, sources: surroundings.sources) {
            try? sink.append(Record(row: row, run: sink.id, condition: condition, fired: .stuck, note: "forced exit"))
        }
        do {
            try exits.arm { [self] in close() }
        } catch {
            try run.finishRest(reason: "the hot key could not be registered")
            throw error
        }
    }

    private static func checked(
        target: String, desktop: any Desktop, terminalPID: Int?
    ) throws(SessionRefusal) -> Display {
        do {
            return try safetyCheck(
                target: target, displays: desktop.displays(), windows: desktop.windows(), terminalPID: terminalPID)
        } catch {
            throw .unsafe(error)
        }
    }

    // MARK: The window

    /// Checks the refusals again, because the owner may have moved things while the command waited, and
    /// makes the window. It is not on screen yet.
    public func prepareWindow(level: Int) throws {
        let display = try Self.checked(target: target, desktop: desktop, terminalPID: terminalPID)
        guard !isClosed, window == nil else { return }
        let window = makeWindow { [exits] in exits.request(.exit(.mouse)) }
        window.setLevel(level)
        window.setFrame(frame(on: display))
        try run.step(numbers: [Record.windowKey: Double(window.id)], note: "window made")
        // Before `window` is set: `orderIn` does nothing without it, so the limit is always running first.
        exits.startLimit()
        self.window = window
        self.level = level
        current = .show(on: display)
    }

    /// The only call that puts the window on screen. Does nothing without a window, after an exit, or
    /// while the target display is not usable.
    public func orderIn() {
        wanted = true
        guard let window, !isClosed, exits.requested == nil, case .show = current else { return }
        window.setCountdown(exits.remaining)
        window.orderFront(ShowPermit())
    }

    public func orderOut() {
        wanted = false
        window?.orderOut()
    }

    public func setLevel(_ level: Int) {
        self.level = level
        window?.setLevel(level)
    }

    public func setAlpha(_ alpha: Double, over seconds: Double = 0) {
        window?.setAlpha(alpha, over: seconds)
    }

    /// Ends the session: every way out, and the end of a command, comes through here.
    private func close() {
        guard !isClosed else { return }
        isClosed = true
        // Logged first, so that it is there even if closing gets stuck.
        if case .exit(let exit) = exits.requested {
            try? run.sink.append(
                Record(row: run.rows[0], run: run.sink.id, condition: run.condition, fired: exit, note: "exit used"))
        }
        window?.close()
    }

    /// Closes the window at the end of a command, if no exit did. The process then has a second left.
    public func finish() {
        exits.request(.finished)
        close()
    }

    /// Ends a session that never got to `measure`.
    public func abandon(reason: String) throws {
        finish()
        try run.finishRest(reason: reason)
    }

    /// Why the run was cut short.
    public var endedBy: String { "ended by \(exits.requested?.name ?? "nothing")" }

    func frame(on display: Display) -> CGRect {
        switch size {
        case .full: return display.bounds
        case .centered(let size):
            return CGRect(
                x: (display.bounds.midX - size.width / 2).rounded(),
                y: (display.bounds.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        case .corner:
            let width = min(960, (display.bounds.width / 2).rounded(.down))
            let height = min(540, (display.bounds.height / 2).rounded(.down))
            return CGRect(
                x: display.bounds.maxX - 40 - width, y: display.bounds.maxY - 40 - height,
                width: width, height: height)
        }
    }

    // MARK: Displays

    /// Puts the window where it belongs. For a display signal it does so even if nothing seems to have
    /// changed, because the first of two signals can come before AppKit knows the new arrangement.
    /// Sampling only acts on a change: otherwise it would keep pushing the window to the front.
    public func displaysChanged(_ signal: DisplaySignal, added: Bool = false) {
        guard let window, !isClosed else { return }
        var next = placement(target: target, displays: desktop.displays())
        // macOS may have moved Terminal to this display meanwhile. While it is there the window stays
        // hidden; sampling asks again.
        if case .show = next, next != current {
            do {
                _ = try Self.checked(target: target, desktop: desktop, terminalPID: terminalPID)
            } catch {
                next = .hide(reason: "refused, \(error)")
            }
        }
        let changed = next != current
        if case .hide = next { window.orderOut() }
        let wasHidden = if case .hide = current { true } else { false }
        if added, wasHidden, returnedAt == nil { returnedAt = clock.steady }
        guard changed || signal != .sampling else { return }
        current = next
        if case .show(let display) = next {
            window.setFrame(frame(on: display))
            if wanted { orderIn() }
        }
        guard changed else { return }
        placementChanges += 1
        changedAt = clock.steady
        let note: String
        switch next {
        case .hide(let reason):
            returnedAt = nil
            note = "hidden: \(reason)"
            run.say("The window is hidden: \(reason). Terminal has to be on the other display.")
        case .show:
            if wasHidden, returnedAt == nil { returnedAt = clock.steady }
            note = wasHidden ? "shown again" : "display changed, frame set again"
        }
        try? run.step(note: "\(note) (\(signal.rawValue))")
    }

    // MARK: Sampling

    /// Seconds between two samples.
    public static let interval = 0.05

    /// Waits, then brings placement and countdown up to date. False: the window has been closed, stop.
    public func pause(_ seconds: Double = interval) async -> Bool {
        await clock.sleep(seconds)
        displaysChanged(.sampling)
        window?.setCountdown(exits.remaining)
        return !isClosed && exits.requested == nil
    }

    /// Our window as the window list has it, or nil if it is not on screen.
    func ourWindow(in windows: [Window]) -> Window? {
        guard let window else { return nil }
        return windows.first { $0.id == window.id }
    }

    /// What is above our window. A wrong frame or alpha of our own counts as not listed.
    public func stackingNow(enginePID: Int?, windows: [Window]) -> Stacking {
        guard case .show(let display) = current, let ours = ourWindow(in: windows),
            ours.bounds == frame(on: display), ours.alpha > 0.99
        else { return .notListed }
        return stacking(ours: ours.id, enginePID: enginePID, on: display, windows: windows)
    }
}
