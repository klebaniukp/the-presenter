import ApplicationServices
import ClickerKit
import Foundation
import IOKit.hid
import IOKit.hidsystem
import SpikeRun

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
            if elements {
                say("    elements: \(interface.elements.map(hex).joined(separator: " "))")
                say("    descriptor: \(interface.descriptor.map { String($0.prefix(8)) } ?? "not readable")")
            }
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
    say("descriptors: \(all.count { $0.descriptor != nil }) of \(all.count) readable")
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

/// What a tap that can discard events needs. No document says which check decides, so both must agree. Nil:
/// allowed; otherwise the check that said no. Both only check, neither prompts.
private func missingAccessibility() -> String? {
    if IOHIDCheckAccess(kIOHIDRequestTypePostEvent) != kIOHIDAccessTypeGranted { return "the check for posting events" }
    return AXIsProcessTrusted() ? nil : "the check for trusted processes"
}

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

/// Checks everything; `runSession` then arms the exits, and only then opens the first device. Returns only
/// if the command is refused: otherwise the process ends with the run.
func runCapture(_ command: Command, runs: URL) throws -> Int32 {
    let clearance: Clearance
    do {
        let profile: Profile? =
            switch command {
            case .exits(let alias, _, _), .listen(let alias, _, _), .seize(let alias, _, _), .tap(let alias, _, _, _):
                try readProfile(alias, in: runs)
            default: nil
            }
        clearance = try preflight(
            command, asRoot: geteuid() == 0, profile: profile, records: try RunLog.read(directory: runs).records,
            mappingSet: { readMappingSet(vendor: profile?.vendor, product: profile?.product) },
            permission: hasPermission, accessibility: missingAccessibility)
    } catch let stop as Stop {
        printError(stop.message)
        return stop.code
    } catch let problem as ProfileProblem {
        printError("the stored profile cannot be used (\(problem)): run learn again")
        return 2
    }

    let name = CommandLine.arguments.dropFirst().first ?? ""
    let log = try RunLog(directory: runs, command: name)
    runSession(
        clearance, registry: SystemRegistry(), devices: { HIDCapture(queue: $0) }, tap: { EventTap($0) }, log: log,
        folder: runs,
        mappingSet: { readMappingSet(vendor: clearance.profile?.vendor, product: clearance.profile?.product) })
}

/// The tool's half of `note 0`, from this new process. Nil if the run is no exit run.
func checkExit(run: String, records: [Record]) -> Record? {
    let registry = SystemRegistry()
    let hadTap = records.contains { $0.row == "0" && $0.run == run && $0.condition.route.hasPrefix("tap/") }
    return exitCheck(
        run: run, records: records, processStart: processStart,
        clientsLeft: { pid in
            // A list that cannot be read does not show that the tap is gone.
            registry.clientCount(ofProcess: pid) + (hadTap ? eventTaps(ofProcess: pid)?.count ?? 1 : 0)
        })
}
