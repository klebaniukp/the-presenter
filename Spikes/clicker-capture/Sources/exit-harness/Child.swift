import ClickerKit
import Foundation
import SpikeRun

// The tool under test: the wiring of `clicker-spike`, with made-up devices.

private let keyboardID: UInt64 = 100
private let pageDown = Usage(page: Usage.keyboardPage, id: 0x4E)
private let pageUp = Usage(page: Usage.keyboardPage, id: 0x4B)

private func interface(_ id: UInt64, vendor: Int, transport: String, builtIn: Bool, descriptor: String) -> Interface {
    let keyboard = Usage(page: 1, id: 6)
    return Interface(
        registryID: id, vendor: vendor, product: 1, location: 1, transport: transport, builtIn: builtIn,
        heldByOther: false, primary: keyboard, usages: [keyboard], elements: [], descriptor: descriptor,
        name: "made-up \(vendor)")
}

private let keyboard = interface(keyboardID, vendor: 1, transport: "FIFO", builtIn: true, descriptor: "keyboard")
private func clicker(_ id: UInt64) -> Interface {
    interface(id, vendor: 2, transport: "USB", builtIn: false, descriptor: "clicker")
}

/// Creates no tap: it only notes what it was asked for. Its thread is the real one.
private final class MadeUpTap: EventTapping {
    let exits: SystemExits
    let workspace: Workspace

    init(_ exits: SystemExits, _ workspace: Workspace) {
        self.exits = exits
        self.workspace = workspace
    }

    func create(
        _ request: TapRequest, _ watcher: TapWatcher, disabled: @escaping @Sendable (String) -> Void
    ) -> Bool {
        guard exits.tapLoop != nil else { return false }
        workspace.note("tap \(tapOption(request, listening: "listening", discarding: "discarding"))")
        return true
    }

    func remove() { workspace.note("tap off") }
    func isListed() -> Bool { true }

    /// Blocks the tap's thread for good, as a callback would that never returns.
    func block() {
        guard let loop = exits.tapLoop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { while true { sleep(60) } }
        CFRunLoopWakeUp(loop)
    }
}

/// Unchecked: everything is touched on the capture queue only.
private final class MadeUpDevices: LiveDevices, DeviceRegistry, @unchecked Sendable {
    let test: Case
    let workspace: Workspace
    let crashReporter: [Int32: sigaction]
    /// Set before anything runs.
    var queue: DispatchQueue!
    var tap: MadeUpTap!
    private var connected = [keyboard, clicker(1)]
    private var opened: [UInt64: UInt32] = [:]
    private var opensOfClicker = 0
    private var onEvent: (KeyEvent, UInt64) -> Void = { _, _ in }
    private var onChange: () -> Void = {}

    init(_ test: Case, _ workspace: Workspace, crashReporter: [Int32: sigaction]) {
        self.test = test
        self.workspace = workspace
        self.crashReporter = crashReporter
    }

    func interfaces() -> [Interface] { connected }

    func clients(of interface: UInt64) -> [DeviceClient] {
        opened[interface].map { [DeviceClient(pid: getpid(), options: Int($0), opened: true)] } ?? []
    }

    func start(onEvent: @escaping (KeyEvent, UInt64) -> Void, onChange: @escaping () -> Void) {
        self.onEvent = onEvent
        self.onChange = onChange
    }

    func open(_ request: OpenRequest) -> OpenFailure? {
        let options = openOptions(request, seize: 1)
        opened[request.interface] = options
        workspace.note("open \(request.interface) \(options == 0 ? "shared" : "exclusive")")
        if request.interface == keyboardID {
            // For the control case: every exit is armed by now.
            for (number, var action) in crashReporter { sigaction(number, &action, nil) }
            if test.moment != .proof { after(0.7) { $0.typeGo() } }
        } else {
            // First as a possible keyboard, then to be recognised, then for the run.
            opensOfClicker += 1
            if opensOfClicker == 2 { after(0.1) { $0.press(pageDown, from: 1) } }
            if opensOfClicker == 3 { runBegins() }
        }
        return nil
    }

    func close(_ interface: UInt64) {
        if case .blockClose = test.fault, opensOfClicker == 3 { while true { sleep(60) } }
        opened[interface] = nil
        workspace.note("close \(interface)")
    }

    private func runBegins() {
        workspace.note("running")
        if case .learn = test.command {
            return after(0.1) { devices in
                for key in [pageDown, pageUp] { for _ in 0..<3 { devices.press(key, from: 1) } }
            }
        }
        after(0.5) { $0.strike() }
    }

    private func strike() {
        switch test.fault {
        case .none, .blockClose: break
        case .blockMain:
            workspace.note("struck")
            DispatchQueue.main.async { while true { sleep(60) } }
        case .blockTap:
            workspace.note("struck")
            tap.block()
        case .trap:
            workspace.note("struck")
            let empty = opened.keys.filter { $0 == 0 }
            print(empty[opened.count])
        case .raise(let number):
            workspace.note("struck")
            raise(number)
        case .goAway:
            connected = [keyboard]
            onChange()
            after(1) { devices in
                devices.connected = [keyboard, clicker(7)]
                devices.onChange()
            }
        }
    }

    private func typeGo() { for id: UInt32 in [0x0A, 0x12, 0x28] { press(Usage(page: 7, id: id), from: keyboardID) } }

    private func press(_ usage: Usage, from interface: UInt64) {
        for value in [1, 0] {
            let ticks = mach_absolute_time()
            onEvent(KeyEvent(interface: interface, usage: usage, value: value, ticks: ticks), ticks)
        }
    }

    private func after(_ seconds: Double, _ action: @escaping @Sendable (MadeUpDevices) -> Void) {
        queue.asyncAfter(deadline: .now() + seconds) { action(self) }
    }
}

/// Six passed exit runs, in memory only: a seize of ten seconds needs them.
private func provenRecords() -> [Record] {
    Exit.allCases.flatMap { exit -> [Record] in
        let condition = Condition(clicker: "C1", transport: "USB", route: "shared/\(exit.rawValue)", env: "none")
        func record(tool: Bool? = nil, owner: Bool? = nil, fired: Exit? = nil, key: String? = nil) -> Record {
            Record(
                row: "0", run: exit.rawValue, condition: condition, tool: tool, owner: owner, fired: fired,
                numbers: key.map { [$0: 1] } ?? [:])
        }
        return [
            record(key: Record.startedKey), record(key: Record.seenAtStartKey), record(fired: exit),
            record(tool: true), record(owner: true),
        ]
    }
}

func runChild(_ test: Case, _ workspace: Workspace) throws -> Never {
    // Whatever happens to the parent: no child lives longer than this.
    alarm(30)
    var crashReporter: [Int32: sigaction] = [:]
    if test.keepsCrashReporter {
        for number in SignalRules.endAtOnce {
            var action = sigaction()
            sigaction(number, nil, &action)
            crashReporter[number] = action
        }
    }
    // From here on as `clicker-spike` does it.
    SystemExits.endCrashesAtOnce()
    // The terminal is ours once the parent process has made us its foreground group.
    let start = now()
    while tcgetpgrp(STDIN_FILENO) != getpgrp(), now() - start < 5 { usleep(1000) }

    let mapping: [Chord: Action] = [Chord(usage: pageDown): .next, Chord(usage: pageUp): .previous]
    let profile = Profile(
        alias: "C1", vendor: 2, product: 1, transport: "USB", mapping: mapping,
        senders: [InterfaceShape(of: clicker(1))])
    let clearance = try preflight(
        test.command, asRoot: false, profile: profile, records: provenRecords(), mappingSet: { false },
        permission: { true }, accessibility: { true })
    let devices = MadeUpDevices(test, workspace, crashReporter: crashReporter)
    runSession(
        clearance, registry: devices,
        devices: { queue in
            devices.queue = queue
            return devices
        },
        tap: { exits in
            devices.tap = MadeUpTap(exits, workspace)
            return devices.tap
        }, log: try RunLog(directory: workspace.folder.appending(path: "runs"), command: "harness"),
        folder: workspace.folder, mappingSet: { false })
}
