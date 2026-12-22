// Everything a session touches, made up: no device, registry, signal or clock of the system.
import Foundation

@testable import ClickerKit

let goKeys = [key(0x0A), key(0x12), key(0x28)]
let ownPID: Int32 = 42

struct LogBroken: Error {}

/// Unchecked: each test uses its world on one thread, except where `logStuck` runs on another, which the
/// guard waits for.
final class World: DeviceRegistry, DeviceOpener, SpikeClock, ExitSources, RecordSink, EventTapping, @unchecked Sendable
{
    /// What happened, in order.
    var events: [String] = []
    var said: [String] = []

    // The clock.
    var steady = 0.0
    var wallOffset = 0.0
    var sleptSeconds = 0.0
    var wall: Double { steady + wallOffset }
    var awake: Double { steady - sleptSeconds }

    // The registry.
    var connected = [laptop, clicker]
    var others: [UInt64: [DeviceClient]] = [:]
    var readings = 0
    var openOptionsOf: [UInt64: UInt32] = [:]
    var showsOurClient = true

    // The opener.
    var failures: [UInt64: [OpenFailure]] = [:]
    var whileOpening: ((OpenRequest) -> Void)?
    /// Every open that was tried.
    var requests: [(request: OpenRequest, options: UInt32)] = []

    // The exits.
    var signal: ((Int32) -> Void)?
    var timer: (() -> Void)?
    var beats: [Watched: () -> Void] = [:]
    var stuck: Set<Watched> = []
    private var scheduled: [(at: Double, action: () -> Void)] = []

    // The event tap. Without `hasTap` the session has none.
    var hasTap = false
    var tapFails = false
    var tapIsListed = true
    var whileCreating: (() -> Void)?
    var tapRequests: [TapRequest] = []
    var watcher: TapWatcher?
    var disabled: ((String) -> Void)?

    // The log.
    let id: String
    var records: [Record] = []
    var logFails: (Record) -> Bool = { _ in false }

    var mapping: Bool? = false
    var saved: Profile?
    var session: CaptureSession!

    init(run: String = "20260101-120000-000-42-exits") { id = run }

    // MARK: The protocols

    func interfaces() -> [Interface] {
        readings += 1
        return connected
    }

    func clients(of interface: UInt64) -> [DeviceClient] {
        let ours = openOptionsOf[interface].map { DeviceClient(pid: ownPID, options: Int($0), opened: true) }
        return (others[interface] ?? []) + (showsOurClient ? [ours].compactMap(\.self) : [])
    }

    func open(_ request: OpenRequest) -> OpenFailure? {
        let options = openOptions(request, seize: 1)
        requests.append((request, options))
        events.append("open \(request.interface)\(options == 0 ? "" : " exclusive")")
        whileOpening?(request)
        if var left = failures[request.interface], !left.isEmpty {
            // Failures are for the exclusive opens, unless there is no other.
            let failure = left.removeFirst()
            failures[request.interface] = left
            return failure
        }
        openOptionsOf[request.interface] = options
        return nil
    }

    func close(_ interface: UInt64) {
        events.append("close \(interface)")
        openOptionsOf[interface] = nil
    }

    func watchSignals(_ action: @escaping @Sendable (Int32) -> Void) {
        events.append("signals")
        signal = action
    }

    func startTimer(_ tick: @escaping @Sendable () -> Void) {
        events.append("timer")
        timer = tick
    }

    func startBeats(of thread: Watched, _ beat: @escaping @Sendable () -> Void) {
        events.append("beats \(thread)")
        beats[thread] = beat
    }

    func onCapture(after seconds: Double, _ action: @escaping @Sendable () -> Void) {
        if seconds == 0, !stuck.contains(.capture) { action() } else { scheduled.append((steady + seconds, action)) }
    }

    func exitProcess() { events.append("_exit") }

    func create(
        _ request: TapRequest, _ watcher: TapWatcher, disabled: @escaping @Sendable (String) -> Void
    ) -> Bool {
        tapRequests.append(request)
        events.append("tap \(tapOption(request, listening: "listening", discarding: "discarding"))")
        whileCreating?()
        guard !tapFails else { return false }
        self.watcher = watcher
        self.disabled = disabled
        return true
    }

    func remove() { events.append("tap off") }
    func isListed() -> Bool { tapIsListed }

    func append(_ record: Record) throws {
        if logFails(record) { throw LogBroken() }
        records.append(record)
        events.append("record \(record.row)")
    }

    // MARK: What the test does

    func advance(_ seconds: Double) {
        for _ in 0..<Int((seconds * 10).rounded()) {
            steady += 0.1
            if !stuck.contains(.main) { beats[.main]?() }
            if !stuck.contains(.tap) { beats[.tap]?() }
            if !stuck.contains(.capture) {
                beats[.capture]?()
                let due = scheduled.filter { $0.at <= steady + 1e-6 }
                scheduled.removeAll { $0.at <= steady + 1e-6 }
                for entry in due { entry.action() }
                session?.tick()
            }
            timer?()
        }
    }

    /// Also makes the session.
    @discardableResult
    func start(_ clearance: Clearance) -> CaptureSession {
        session = CaptureSession(
            clearance,
            CaptureSession.Surroundings(
                registry: self, opener: self, clock: self, sources: self, sink: self, pid: ownPID,
                // One tick is a millisecond.
                timebase: (1_000_000, 1), say: { [self] in said.append($0) }, save: { [self] in saved = $0 },
                mappingSet: { [self] in mapping },
                block: { [self] thread in
                    events.append(thread == .capture ? "block" : "block \(thread)")
                    stuck.insert(thread)
                },
                crash: { [self] in events.append("crash") }, done: { [self] in events.append("done \($0)") },
                tap: hasTap ? self : nil))
        session.start()
        return session
    }

    func send(_ usage: Usage, _ value: Int, from interface: UInt64, latencyMs: UInt64 = 2) {
        let ticks = UInt64(steady * 1000)
        session.handle(
            KeyEvent(interface: interface, usage: usage, value: value, ticks: ticks), receivedAt: ticks + latencyMs)
    }

    func press(_ usage: Usage, from interface: UInt64) {
        send(usage, 1, from: interface)
        send(usage, 0, from: interface)
    }

    func typeGo(on interface: UInt64 = laptop.registryID) {
        for usage in goKeys { press(usage, from: interface) }
        advance(0.4)
    }

    /// The keyboard proof and the press on the clicker.
    func prove(clicker interface: UInt64 = clicker.registryID) {
        typeGo()
        press(pageDown.usage, from: interface)
    }

    func connect(_ interfaces: [Interface]) {
        connected = interfaces
        session.devicesChanged()
    }

    /// A key event as the system would hand it to the tap. True: it reaches the other apps.
    @discardableResult func event(_ usage: Usage, _ edge: Edge, modifiers: Set<UInt32> = []) -> Bool {
        watcher!.passes(
            TapEvent(keyCode: keyCode(of: usage)!, edge: edge, isRepeat: false, modifiers: modifiers, at: steady))
    }

    /// A press with its events, a tenth of a second after what came before. Which of the two edges went through.
    @discardableResult func pressWithEvents(_ usage: Usage, from interface: UInt64) -> [Bool] {
        advance(0.1)
        return [(1, Edge.down), (0, .up)].map { value, edge in
            send(usage, value, from: interface)
            return event(usage, edge)
        }
    }

    // MARK: What the test asks

    func count(_ event: String) -> Int { events.count { $0 == event } }
    var exclusiveOpens: [UInt64] { requests.filter { $0.options != 0 }.map(\.request.interface) }
    var openNow: Set<UInt64> { Set(openOptionsOf.keys) }
    func records(_ row: String) -> [Record] { records.filter { $0.row == row } }
}

/// Exit runs that have passed: all six `shared` ones, and those of a seize as `holder`.
func provenExits(seized holder: String? = nil) -> [Record] {
    Exit.allCases.flatMap { exitRun("shared/\($0.rawValue)") }
        + (holder.map { holder in Exit.underSeize.flatMap { exitRun("seized-\(holder)/\($0.rawValue)") } } ?? [])
}

func cleared(
    _ command: Command, asRoot: Bool = false, profile stored: Profile? = profile(),
    records: [Record] = provenExits(seized: "user") + provenExits(seized: "root"), mapping: Bool? = false,
    permission: Bool = true, accessibility: Bool = true
) throws -> Clearance {
    try preflight(
        command, asRoot: asRoot, profile: stored, records: records, mappingSet: { mapping }, permission: { permission },
        accessibility: { accessibility ? nil : "a made-up check" })
}

let seizing = Command.seize(alias: "C1", exit: nil, RunOptions())
let listening = Command.listen(alias: "C1", mapped: false, RunOptions())
let learning = Command.learn(alias: "C1", RunOptions())
func tapping(swallow: Bool, exit: Exit? = nil, seconds: Int = 10) -> Command {
    .tap(alias: "C1", swallow: swallow, exit: exit, RunOptions(seconds: seconds))
}
func proving(_ exit: Exit, seconds: Int = 10) -> Command { .exits(alias: "C1", exit, RunOptions(seconds: seconds)) }
func provingSeized(_ exit: Exit) -> Command { .seize(alias: "C1", exit: exit, RunOptions(seconds: 10)) }
