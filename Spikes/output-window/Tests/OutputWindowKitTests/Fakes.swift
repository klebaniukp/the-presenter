import CoreGraphics
import Foundation
import Testing

@testable import OutputWindowKit

let enginePID = 100
let terminalPID = 400
let ourPID = 300
/// The main display, 2560 x 1440, and a second one to its right.
let target = Display(
    id: 1, uuid: "uuid-A", bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), mirrored: false)
let second = Display(
    id: 2, uuid: "uuid-B", bounds: CGRect(x: 2560, y: 0, width: 1920, height: 1080), mirrored: false)
let terminalAway = Window(
    id: 1, pid: terminalPID, layer: 0, bounds: CGRect(x: 2600, y: 40, width: 800, height: 600), alpha: 1)
/// Status, pop-up, screen saver, shielding; made up, in the order of the real ones.
let namedLevels = [25, 101, 1000, 5000]

func engineShow(layer: Int, on display: Display = target, id: Int = 50) -> Window {
    Window(id: id, pid: enginePID, layer: layer, bounds: display.bounds, alpha: 1)
}

/// All row 0 lines passed, for both policies.
let provenExits = exitConditions.flatMap { name in
    [
        Record(row: "0", run: name, condition: Condition(name: name), tool: true),
        Record(row: "0", run: name, condition: Condition(name: name), owner: true),
    ]
}

final class FakeSink: RecordSink, @unchecked Sendable {
    let id = "run-1"
    private let lock = NSLock()
    private var stored: [Record] = []
    /// Waited for by every `append`, to imitate a log that hangs.
    let blocked: DispatchSemaphore?

    init(blocked: DispatchSemaphore? = nil) { self.blocked = blocked }

    var records: [Record] { lock.withLock { stored } }
    func append(_ record: Record) throws {
        blocked?.wait()
        lock.withLock { stored.append(record) }
    }
}

@MainActor
final class FakeWindow: OutputWindow {
    private unowned let world: World
    let id = 9
    private(set) var frame = CGRect.zero
    private(set) var level = 0
    private(set) var alpha = 1.0
    private(set) var isOnScreen = false

    init(world: World) { self.world = world }

    func setFrame(_ bounds: CGRect) {
        frame = bounds
        world.events.append("frame")
    }
    func setLevel(_ level: Int) { self.level = level }
    func setAlpha(_ alpha: Double, over seconds: Double) { self.alpha = alpha }
    func setCountdown(_ seconds: Int) {}
    func orderFront(_ permit: ShowPermit) {
        isOnScreen = true
        world.events.append("front")
    }
    func orderOut() {
        isOnScreen = false
        world.events.append("out")
    }
    func close() {
        isOnScreen = false
        world.events.append("close")
    }
}

/// The whole system in memory. Time only passes in `sleep`; every step runs the script and the timer.
/// Unchecked: tests are on the main actor, and `sleep` goes there before it touches anything.
final class World: SpikeClock, ExitSources, @unchecked Sendable {
    var events: [String] = []
    var connected = [target, second]
    var others = [terminalAway]
    var frontmost: Int? = terminalPID
    var window: FakeWindow?
    var hotKeyWorks = true
    var mainIsBlocked = false
    /// How far the time of day has been moved.
    var wallOffset = 0.0
    var onExit: () -> Void = {}
    private(set) var time = 0.0
    private var script: [(at: Double, action: @MainActor () -> Void)] = []

    private(set) var hotKey: (@Sendable () -> Void)?
    private(set) var signal: (@Sendable (Int32) -> Void)?
    private(set) var tick: (@Sendable () -> Void)?
    private(set) var doubleClick: (@Sendable () -> Void)?

    func at(_ time: Double, _ action: @escaping @MainActor () -> Void) { script.append((time, action)) }

    // MARK: Clock

    var steady: Double { time }
    var wall: Double { 1_000_000 + time + wallOffset }

    func sleep(_ seconds: Double) async { await MainActor.run { advance(seconds) } }

    @MainActor func advance(_ seconds: Double) {
        time += seconds
        let due = script.filter { $0.at <= time }
        script.removeAll { $0.at <= time }
        for step in due { step.action() }
        tick?()
        if time > 1000, let signal {
            Issue.record("nothing ended the run")
            signal(SIGTERM)
        }
    }

    // MARK: Exits

    func registerHotKey(_ action: @escaping @Sendable () -> Void) -> Bool {
        events.append("hot key")
        if hotKeyWorks { hotKey = action }
        return hotKeyWorks
    }
    func watchSignals(_ action: @escaping @Sendable (Int32) -> Void) {
        events.append("signals")
        signal = action
    }
    func startTimer(_ tick: @escaping @Sendable () -> Void) {
        events.append("timer")
        self.tick = tick
    }
    func onMain(_ action: @escaping @MainActor @Sendable () -> Void) {
        guard !mainIsBlocked else { return }
        MainActor.assumeIsolated { action() }
    }
    /// Nothing that happens later would happen for real.
    func exitProcess() {
        events.append("_exit")
        onExit()
    }

}

extension World: Desktop {
    func displays() -> [Display] { connected }
    func frontmostPID() -> Int? { frontmost }
    /// By level; ours in front of others at the same level.
    func windows() -> [Window] {
        var list = others
        if let window, window.isOnScreen {
            let ours = Window(
                id: window.id, pid: ourPID, layer: window.level, bounds: window.frame, alpha: window.alpha)
            list.insert(ours, at: 0)
        }
        return list.enumerated()
            .sorted { ($1.element.layer, $0.offset) < ($0.element.layer, $1.offset) }.map(\.element)
    }

    var surroundings: OutputSession.Surroundings {
        OutputSession.Surroundings(desktop: self, clock: self, sources: self) { [self] doubleClick in
            events.append("made")
            self.doubleClick = doubleClick
            let made = FakeWindow(world: self)
            window = made
            return made
        }
    }

    @MainActor func session(
        seconds: Int = 60, purpose: OutputSession.Purpose = .measuring(.accessory, records: provenExits),
        rows: [String] = ["1"], condition: String = "accessory/still", sink: FakeSink = FakeSink()
    ) throws -> OutputSession {
        try OutputSession(
            target: target.uuid, limit: try #require(TimeLimit(seconds: seconds)), purpose: purpose,
            terminalPID: terminalPID, surroundings: surroundings,
            makeRun: { try Run(rows: rows, condition: Condition(name: condition), sink: sink, say: { _ in }) })
    }

    func count(_ event: String) -> Int { events.count { $0 == event } }
}
