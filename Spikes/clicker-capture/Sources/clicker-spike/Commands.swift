import ClickerKit
import Foundation
import IOKit.hid
import IOKit.hidsystem

/// Written at once, without a buffer, and without a crash if Terminal is gone.
@Sendable func say(_ text: String) {
    try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
}

// MARK: Commands that open nothing

func listDevices(elements: Bool) {
    let registry = SystemRegistry()
    let all = registry.interfaces()
    let present = groups(all).sorted { $0.value[0].registryID < $1.value[0].registryID }
    for (key, members) in present {
        let number = { (value: Int?) in value.map(String.init) ?? "none" }
        say("\(members.compactMap(\.name).first ?? "no name")")
        say("  vendor \(number(key.vendor)), product \(number(key.product)), \(key.transport ?? "no transport")")
        for interface in members {
            let usages = interface.usages.map(hex).joined(separator: " ")
            say("  interface \(interface.primary.map(hex) ?? "none"), usages \(usages.isEmpty ? "none" : usages)")
            for client in registry.clients(of: interface.registryID) { say("    client: \(client.text)") }
            if elements { say("    elements: \(interface.elements.map(hex).joined(separator: " "))") }
        }
        if let refusal = deviceRefusal(members) {
            say("  refused: \(refusal.rawValue)")
        } else if members.contains(where: \.heldByOther) {
            say("  refused: \(Refusal.heldByOther.rawValue)")
        } else {
            say("  not refused by itself; a seize still needs learn, a keyboard proof and a press")
        }
    }
    say("\(present.count) devices, \(all.count) interfaces")
}

private func hex(_ usage: Usage) -> String {
    "\(String(usage.page, radix: 16, uppercase: true))/\(String(usage.id, radix: 16, uppercase: true))"
}

func selfCheck() -> Int32 {
    let registry = SystemRegistry()
    let all = registry.interfaces()
    let holes = guardHoles(all)
    let guardResult = holes.isEmpty ? "all refused without a proven keyboard" : "HOLES"
    say("guard: \(groups(all).count) devices, \(all.count) interfaces, \(guardResult)")
    for hole in holes { say("  \(hole)") }
    let signals = SystemExits.signalsNotAsRuled()
    say("signals: \(signals.isEmpty ? "as ruled" : "WRONG for \(signals)")")
    let bounds = TimeLimit.allowed
    let limitHolds =
        TimeLimit(seconds: bounds.lowerBound - 1) == nil && TimeLimit(seconds: bounds.upperBound + 1) == nil
        && TimeLimit(seconds: 0) == nil
    say(
        "time limit: \(bounds.lowerBound) to \(bounds.upperBound) s, default \(TimeLimit.standard.seconds) s, "
            + (limitHolds ? "nothing outside" : "WRONG"))
    let opened = registry.clientCount(ofProcess: getpid())
    say("devices opened by this process: \(opened)")
    let isFine = !all.isEmpty && holes.isEmpty && signals.isEmpty && limitHolds && opened == 0
    say(isFine ? "self-check passed" : "self-check FAILED")
    return isFine ? 0 : 1
}

/// Only checks; this never prompts.
private func hasPermission() -> Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }

func showAccess(ask: Bool) -> Int32 {
    // The only call in the tool that is meant to prompt.
    if ask { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
    let state = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
    let name =
        switch state {
        case kIOHIDAccessTypeGranted: "granted"
        case kIOHIDAccessTypeDenied: "denied"
        default: "not decided"
        }
    say("Input Monitoring: \(name)")
    return state == kIOHIDAccessTypeGranted ? 0 : 3
}

// MARK: Commands that open devices

/// The stored profile, nil if there is none.
private func readProfile(_ alias: String, in runs: URL) throws -> Profile? {
    let data: Data
    do {
        data = try readSafely("\(alias).json", in: runs, maximum: Profile.maximumBytes)
    } catch let error as POSIXError where error.code == .ENOENT {
        return nil
    }
    return try Profile.read(data)
}

/// Checks everything, arms the exits, and only then opens the first device. Does not return once the
/// run has begun: the process ends with it. Not on the main actor, nor is `readLines`: their closures run
/// on the capture queue, and one that belonged to the main actor would trap there.
func runCapture(_ command: Command, runs: URL) throws -> Int32 {
    let clearance: Clearance
    do {
        let profile: Profile? =
            switch command {
            case .exits(let alias, _, _), .listen(let alias, _, _), .seize(let alias, _, _):
                try readProfile(alias, in: runs)
            default: nil
            }
        clearance = try preflight(
            command, asRoot: geteuid() == 0, profile: profile, records: try RunLog.read(directory: runs).records,
            mappingSet: { readMappingSet(vendor: profile?.vendor, product: profile?.product) },
            permission: hasPermission)
    } catch let stop as Stop {
        printError(stop.message)
        return stop.code
    } catch let problem as ProfileProblem {
        printError("the stored profile cannot be used (\(problem)): run learn again")
        return 2
    }

    let name = CommandLine.arguments.dropFirst().first ?? ""
    let log = try RunLog(directory: runs, command: name)
    let exits = SystemExits()
    let capture = HIDCapture(queue: exits.capture)
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let session = CaptureSession(
        clearance,
        CaptureSession.Surroundings(
            registry: SystemRegistry(), opener: capture, clock: SystemClock(), sources: exits, sink: log, pid: getpid(),
            timebase: (timebase.numer, timebase.denom), say: say,
            save: { profile in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(profile).write(to: runs.appending(path: "\(profile.alias).json"), options: .atomic)
            },
            mappingSet: {
                readMappingSet(vendor: clearance.profile?.vendor, product: clearance.profile?.product)
            },
            block: { while true { sleep(60) } },
            crash: { abort() },
            done: { code in
                // What was typed for the proof must not run as a command in the shell.
                tcflush(STDIN_FILENO, TCIFLUSH)
                _exit(code)
            }))
    exits.repeating(every: .milliseconds(250), on: exits.capture) { session.tick() }
    readLines(on: exits) { session.line($0) }
    exits.capture.async {
        capture.start(
            onEvent: { session.handle($0, receivedAt: $1) }, onChange: { session.devicesChanged() })
        session.start()
    }
    exits.capture.activate()
    dispatchMain()
}

/// Lines typed in Terminal, on the capture queue.
private func readLines(on exits: SystemExits, _ action: @escaping @Sendable (String) -> Void) {
    let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: exits.capture)
    input.setEventHandler { [weak input] in
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        guard count > 0 else {
            input?.cancel()
            return
        }
        for line in String(decoding: buffer[..<count], as: UTF8.self).split(separator: "\n") { action(String(line)) }
    }
    input.resume()
    exits.keep(input)
}

/// The tool's half of `note 0`, from this new process. Nil if the run is no exit run.
func checkExit(run: String, records: [Record]) -> Record? {
    let registry = SystemRegistry()
    return exitCheck(
        run: run, records: records, processStart: processStart, clientsLeft: { registry.clientCount(ofProcess: $0) })
}
