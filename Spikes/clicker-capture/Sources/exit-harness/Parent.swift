import ClickerKit
import Foundation

/// The longest a case may take.
private let patience = 20.0

/// What the parent saw of one case.
private struct Sighting {
    var output = ""
    var entries: [(time: Double, text: String)] = []
    var timedOut = false
    var processesLeft = false
    var records: [Record] = []
    var profileStored = false

    func time(of text: String) -> Double? { entries.first { $0.text.hasPrefix(text) }?.time }
    func number(after text: String) -> Int32? {
        entries.first { $0.text.hasPrefix(text) }.flatMap { Int32($0.text.dropFirst(text.count + 1)) }
    }
    var sawCrashPrompt: Bool { output.localizedCaseInsensitiveContains("press space") }
}

private func startOfClock(_ moment: Moment) -> String {
    switch moment {
    case .proof: "open 100"
    case .running: "running"
    case .struck: "struck"
    }
}

/// Runs one case in a terminal of its own and prints a line. True: as expected.
func run(_ test: Case) throws -> Bool {
    let workspace = Workspace(id: UUID())
    try workspace.create()
    defer { try? FileManager.default.removeItem(at: workspace.folder) }
    var (master, terminal): (Int32, Int32) = (-1, -1)
    guard openpty(&master, &terminal, nil, nil, nil) == 0 else { throw SpawnFailed(code: errno) }
    _ = fcntl(master, F_SETFL, O_NONBLOCK)
    let holder: pid_t
    do {
        defer { close(terminal) }
        holder = try startAgain(["--terminal", test.name, workspace.id.uuidString], terminal: terminal, inSession: true)
    }

    var seen = Sighting()
    var isOver = false
    var triggeredAt: Double?
    var typed = 0
    let start = now()
    while !isOver, !seen.timedOut {
        // Always read: a full terminal would block the child.
        read(master, into: &seen.output)
        seen.entries = workspace.entries()
        var status: Int32 = 0
        isOver = waitpid(holder, &status, WNOHANG) == holder
        if case .crashPrompt = test.ending, seen.sawCrashPrompt { break }
        seen.timedOut = !isOver && now() - start > patience

        if triggeredAt == nil, let from = seen.time(of: startOfClock(test.moment)), now() - from > 0.4 {
            triggeredAt = now()
            switch test.trigger {
            case .none: triggeredAt = from
            case .type(let text): type(text, into: master)
            case .terminate: if let tool = seen.number(after: "tool") { kill(tool, SIGTERM) }
            case .closeTerminal:
                close(master)
                master = -1
            }
        }
        if typed < test.typed.count, seen.output.contains(test.typed[typed].after) {
            type(test.typed[typed].text, into: master)
            typed += 1
        }
        usleep(5000)
    }
    // The holder is reaped only when it is over, so until then its number is its own. The tool's group
    // holds the tool and its crash reporter; once it is empty, there is nothing to signal.
    if let group = seen.number(after: "tool"), kill(-group, 0) == 0 {
        if case .crashPrompt = test.ending {} else { seen.processesLeft = isOver }
        kill(-group, SIGKILL)
    }
    if !isOver {
        var status: Int32 = 0
        // It ends by itself once the tool is gone.
        let deadline = now() + 1
        while waitpid(holder, &status, WNOHANG) != holder {
            if now() > deadline { kill(holder, SIGKILL) }
            usleep(5000)
        }
    }
    let promptAt = now()
    if master >= 0 {
        read(master, into: &seen.output)
        close(master)
    }
    seen.entries = workspace.entries()
    seen.records = try RunLog.read(directory: workspace.folder.appending(path: "runs")).records
    seen.profileStored = FileManager.default.fileExists(atPath: workspace.folder.appending(path: "C1.json").path)

    let from = isTriggered(test) ? triggeredAt : seen.time(of: startOfClock(test.moment))
    var end = seen.time(of: "ended")
    if case .crashPrompt = test.ending { end = promptAt }
    let took = from.flatMap { from in end.map { $0 - from } }
    let problems = judge(test, seen, took: took)
    let time = took.map { String(format: "%.2f s", $0) } ?? "-"
    let name = test.name.padding(toLength: 28, withPad: " ", startingAt: 0)
    print("\(problems.isEmpty ? "ok  " : "FAIL") \(name) \(describe(test, seen)), after \(time)")
    for problem in problems { print("       \(problem)") }
    if !problems.isEmpty { print(seen.entries.map { "         \($0.text)" }.joined(separator: "\n")) }
    return problems.isEmpty
}

private func isTriggered(_ test: Case) -> Bool { if case .none = test.trigger { false } else { true } }

private func read(_ master: Int32, into output: inout String) {
    guard master >= 0 else { return }
    var buffer = [UInt8](repeating: 0, count: 4096)
    while case let count = Foundation.read(master, &buffer, buffer.count), count > 0 {
        output += String(decoding: buffer[..<count], as: UTF8.self)
    }
}

private func type(_ text: String, into master: Int32) {
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
}

/// The exit code or signal in a `waitpid` status.
private func ending(_ status: Int32) -> (code: Int32?, signal: Int32?) {
    let signal = status & 0x7F
    return signal == 0 ? ((status >> 8) & 0xFF, nil) : (nil, signal)
}

private func describe(_ test: Case, _ seen: Sighting) -> String {
    if case .crashPrompt = test.ending { return seen.sawCrashPrompt ? "\"Press space\" seen" : "no \"Press space\"" }
    guard let status = seen.number(after: "ended") else { return "did not end" }
    let (code, signal) = ending(status)
    let how = code.map { "exit \($0)" } ?? "signal \(signal ?? 0)"
    let fired = seen.records.filter { $0.row == "0" }.compactMap(\.fired).last
    return "\(how), fired \(fired?.rawValue ?? "none")"
}

private func judge(_ test: Case, _ seen: Sighting, took: Double?) -> [String] {
    var problems: [String] = []
    if seen.timedOut { problems.append("not over after \(Int(patience)) s, killed") }
    if seen.processesLeft { problems.append("a process of it was left, killed") }
    if let took {
        if !test.within.contains(took) { problems.append("expected after \(test.within) s") }
    } else {
        problems.append("the time could not be measured")
    }

    if case .crashPrompt = test.ending {
        if !seen.sawCrashPrompt {
            problems.append("no crash prompt here, so its absence in the other cases proves nothing")
        }
        return problems
    }
    if seen.sawCrashPrompt { problems.append("Swift's crash reporter held the process") }
    let (code, signal) = seen.number(after: "ended").map(ending) ?? (nil, nil)
    switch test.ending {
    case .exit(let expected): if code != expected { problems.append("expected exit code \(expected)") }
    case .signal(let expected): if signal != expected { problems.append("expected signal \(expected)") }
    case .crashPrompt: break
    }

    let exits = seen.records.filter { $0.row == "0" }
    if exits.compactMap(\.fired).last != test.fired { problems.append("expected fired \(test.fired?.rawValue ?? "none")") }
    if test.moment == .proof, !exits.isEmpty { problems.append("row 0 was written before the run") }

    // The devices, in order.
    var open: Set<String> = []
    var opens: [String] = []
    for entry in seen.entries {
        let parts = entry.text.split(separator: " ").map(String.init)
        if parts.first == "open", parts.count == 3 {
            open.insert(parts[1])
            opens.append("\(parts[1]) \(parts[2])")
        } else if parts.first == "close", parts.count == 2 {
            open.remove(parts[1])
        }
    }
    if test.closesAll, !open.isEmpty { problems.append("left open: \(open.sorted().joined(separator: " "))") }
    let isSeize = if case .seize = test.command { true } else { false }
    let expectedOpens: [String]
    if test.moment == .proof {
        expectedOpens = ["100 shared", "1 shared"]
    } else {
        let held = isSeize ? "exclusive" : "shared"
        expectedOpens = ["100 shared", "1 shared", "1 shared", "1 \(held)"] + (isAway(test) ? ["7 \(held)"] : [])
    }
    if opens != expectedOpens { problems.append("opened \(opens), expected \(expectedOpens)") }

    // The tap: created once, after the clicker is open, and removed before any device is closed.
    let running = seen.entries.map(\.text).drop { $0 != "running" }
    let taps = seen.entries.map(\.text).filter { $0.hasPrefix("tap ") }
    if case .tap = test.command {
        let expected = ["tap discarding"] + (test.closesAll ? ["tap off"] : [])
        if taps != expected { problems.append("tap: \(taps), expected \(expected)") }
        if !running.contains("tap discarding") { problems.append("the tap was there before the clicker was open") }
        if test.closesAll, running.first(where: { $0 == "tap off" || $0.hasPrefix("close") }) != "tap off" {
            problems.append("a device was closed before the tap was removed")
        }
    } else if !taps.isEmpty {
        problems.append("a tap in a run without one")
    }

    if !test.typed.isEmpty, seen.number(after: "left") != 0 { problems.append("typed text was left for the shell") }
    if case .learn = test.command {
        if !seen.output.contains("Hold Next") || !seen.profileStored { problems.append("skip did not move on") }
    }
    return problems
}

private func isAway(_ test: Case) -> Bool { if case .goAway = test.fault { true } else { false } }
