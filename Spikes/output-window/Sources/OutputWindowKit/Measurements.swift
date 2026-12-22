import CoreGraphics

public enum Engine: String, CaseIterable, Sendable {
    case keynote, powerpoint

    public var bundleID: String {
        switch self {
        case .keynote: "com.apple.iWork.Keynote"
        case .powerpoint: "com.microsoft.Powerpoint"
        }
    }

    public var name: String { self == .keynote ? "Keynote" : "PowerPoint" }

    /// The id of an engine row, such as `9K`.
    public func row(_ number: Int) -> String { "\(number)\(self == .keynote ? "K" : "P")" }
}

public enum PinStep: String, CaseIterable, Sendable {
    case still, cmdtab, mission, spaces, fullscreen, finder, replug
    case replugPort = "replug-port"
    case sleep, lid, mirror

    public var row: String {
        switch self {
        case .still: "1"
        case .cmdtab: "2"
        case .mission: "3"
        case .spaces, .fullscreen: "4"
        case .finder: "5"
        case .replug, .replugPort: "6"
        case .sleep, .lid, .mirror: "7"
        }
    }

    var instruction: String {
        switch self {
        case .still: "Look at the border on all four sides and at the menu bar."
        case .cmdtab: "Switch apps with Cmd-Tab ten times."
        case .mission: "Open and close Mission Control."
        case .spaces: "Switch desktops."
        case .fullscreen: "Put Safari in full screen on the output display, and back."
        case .finder: "Click Finder, open folders and rename a file."
        case .replug: "Pull the display's cable, wait 10 s, plug it in again."
        case .replugPort: "Pull the display's cable, plug it into another port."
        case .sleep: "Put the Mac to sleep and wake it. The time limit runs on during sleep."
        case .lid: "Close the lid, wait 10 s, open it."
        case .mirror: "Turn mirroring on, wait 10 s, turn it off."
        }
    }

    /// The window is expected to be hidden for a while, and to come back.
    var interrupts: Bool { row == "6" || row == "7" }
}

public enum RevealMethod: String, CaseIterable, Sendable {
    case order, alpha, fade
}

extension Array where Element == Stacking {
    var othersAbove: Double {
        Double(
            count {
                guard case .below(let engine, let others) = $0 else { return false }
                return engine.isEmpty && !others.isEmpty
            })
    }

    var failures: Double {
        Double(count { levelResult([$0]) == .failed })
    }
}

// Every function below ends with the window closed, or leaves that to `measure`.

/// Runs one measurement to its end: the window is closed and every row has its last record, whatever
/// happened in between.
@MainActor
public func measure(
    _ session: OutputSession, _ body: @MainActor (OutputSession) async throws -> Void
) async throws {
    do {
        try await body(session)
    } catch {
        session.finish()
        try session.run.finishRest(reason: "\(error)")
        throw error
    }
    let reason = session.endedBy
    session.finish()
    try session.run.finishRest(reason: reason)
}

// MARK: Row 0

/// Shows the small window until an exit closes it. `block` keeps the main thread busy.
/// Writes no result: `note 0` does, from another process.
@MainActor
public func safety(_ session: OutputSession, expected: Exit, level: Int, block: () -> Void) async throws {
    try session.prepareWindow(level: level)
    session.orderIn()
    guard expected == .stuck else {
        while await session.pause() {}
        return
    }
    // Long enough for the window to be drawn.
    guard await session.pause(1) else { return }
    block()
    while await session.pause() {}
}

// MARK: Rows 1 to 7

/// Seconds after the window was hidden, shown again or moved in which samples do not count.
private let settling = 1.0

@MainActor
public func pin(_ session: OutputSession, step: PinStep, level: Int) async throws {
    let run = session.run
    let known = Set(session.desktop.displays().map(\.uuid))
    try session.prepareWindow(level: level)
    session.orderIn()
    run.say(step.instruction + " The window stays until you close it or the time is up.")

    var samples: [Stacking] = []
    var samplesAfterReturn = 0
    var wasHidden = false
    var wasMissing = false
    var foreign: String?
    var strayed = 0
    var focusTaken = false
    var returnMs: Double?
    var longestGap = 0.0
    var last = session.clock.steady

    while await session.pause() {
        let now = session.clock.steady
        longestGap = max(longestGap, now - last)
        last = now
        let displays = session.desktop.displays()
        let windows = session.desktop.windows()
        let settled = session.changedAt.map { now - $0 >= settling } ?? true

        guard case .show = session.current else {
            wasHidden = true
            returnMs = nil
            samplesAfterReturn = 0
            if !displays.contains(where: { $0.uuid == session.target }) {
                wasMissing = true
                foreign = displays.first { !known.contains($0.uuid) }?.uuid ?? foreign
            }
            if settled, session.ourWindow(in: windows) != nil { strayed += 1 }
            continue
        }
        let sample = session.stackingNow(enginePID: nil, windows: windows)
        if wasHidden, returnMs == nil, sample != .notListed, let returnedAt = session.returnedAt {
            returnMs = (now - returnedAt) * 1000
        }
        guard settled else { continue }
        // Terminal was in front when the command started. Later the owner switches apps himself, but
        // this process must never be the one in front.
        let frontmost = session.desktop.frontmostPID()
        if samples.isEmpty, frontmost != session.terminalPID { focusTaken = true }
        if let ours = session.ourWindow(in: windows), ours.pid == frontmost { focusTaken = true }
        samples.append(sample)
        if wasHidden || longestGap >= 2 { samplesAfterReturn += 1 }
    }

    let result = levelResult(samples)
    var numbers = [
        "samples": Double(samples.count), "failedSamples": samples.failures, Record.othersAboveKey: samples.othersAbove,
        "changes": Double(session.placementChanges), "longestGapMs": longestGap * 1000,
    ]
    let outcome: Outcome
    if step.interrupts {
        numbers["strayedSamples"] = Double(strayed)
        if let returnMs { numbers["returnMs"] = returnMs }
        let returned = session.desktop.displays().first { $0.uuid == session.target }
        if step.row == "6", let returned { numbers["idChanged"] = returned.id == session.startDisplay.id ? 0 : 1 }
        let happened = step.row == "6" ? wasMissing : wasHidden || (step == .sleep && longestGap >= 2)
        if foreign != nil, step.row == "6", returned == nil {
            run.say("The target display is gone and an unknown one is connected; compare with `displays`.")
            outcome = Outcome(false, numbers: numbers, note: "a display with another UUID appeared instead")
        } else if !happened {
            outcome = Outcome(nil, numbers: numbers, note: "not measured: the display never changed")
        } else if strayed > 0 {
            outcome = Outcome(false, numbers: numbers, note: "the window stayed on screen without its display")
        } else if samplesAfterReturn == 0 {
            outcome = Outcome(nil, numbers: numbers, note: "not measured: no sample after the display returned")
        } else {
            outcome = Outcome(result != .failed, numbers: numbers)
        }
    } else if wasHidden {
        outcome = Outcome(nil, numbers: numbers, note: "not measured: the display went away")
    } else if samples.isEmpty {
        outcome = Outcome(nil, numbers: numbers, note: "not measured: no samples")
    } else {
        let focusLost = step == .finder && focusTaken
        outcome = Outcome(
            result != .failed && !focusLost, numbers: numbers,
            note: focusLost ? "the window took the focus" : "")
    }
    session.finish()
    try run.finish(step.row, outcome)
}

// MARK: Finding the show

public enum ShowSearch: Equatable, Sendable {
    case found(Window)
    /// After the wait: nothing on the target, but a show on another display.
    case elsewhere
    case none
    case interrupted
}

/// Seconds to wait for the owner to start the show.
private let showPatience = 60.0

/// A show that is running already is in the baseline, like a maximised editor, and is never found.
private func startRequest(_ engine: Engine) -> String {
    "Start the \(engine.name) show now. If it is running already, end it and start it again."
}

@MainActor
public func waitForShow(
    _ session: OutputSession, engine: Engine, enginePID: Int, baseline: [Window]
) async -> ShowSearch {
    let start = session.clock.steady
    while true {
        let windows = session.desktop.windows()
        if let show = showWindow(enginePID: enginePID, on: session.startDisplay, baseline: baseline, now: windows) {
            return .found(show)
        }
        guard session.clock.steady - start < showPatience else {
            let displays = session.desktop.displays()
            session.run.say("No \(engine.name) show on the target display. Its windows:")
            for window in windows where window.pid == enginePID && window.alpha > 0 {
                session.run.say("  layer \(window.layer), \(described(window.bounds))")
            }
            let elsewhere = displays.contains {
                $0.uuid != session.target
                    && showWindow(enginePID: enginePID, on: $0, baseline: baseline, now: windows) != nil
            }
            return elsewhere ? .elsewhere : .none
        }
        guard await session.pause() else { return .interrupted }
    }
}

private func described(_ bounds: CGRect) -> String {
    "\(Int(bounds.width))x\(Int(bounds.height)) at \(Int(bounds.minX)),\(Int(bounds.minY))"
}

// MARK: Rows 8 and 9

/// Seconds each level is held.
private let holdPerLevel = 3.0

/// `level` nil: the whole ladder. `named`: the system's levels, see `ladder(engineLayer:named:)`.
@MainActor
public func climb(
    _ session: OutputSession, engine: Engine, enginePID: Int, level: Int?, named: [Int]
) async throws {
    let run = session.run
    let (showRow, curtainRow) = (engine.row(8), engine.row(9))
    let baseline = session.desktop.windows()
    run.say(startRequest(engine))

    let show: Window
    switch await waitForShow(session, engine: engine, enginePID: enginePID, baseline: baseline) {
    case .found(let window):
        show = window
    case .elsewhere:
        try run.finish(showRow, Outcome(false, note: "the show is on another display"))
        return try run.finish(curtainRow, Outcome(nil, note: "not measured: no show on the target"))
    case .none:
        return try run.finishRest(reason: "no show appeared")
    case .interrupted:
        return
    }
    let engineWindows = session.desktop.windows().count { $0.pid == enginePID && $0.alpha > 0 }
    try run.finish(
        showRow,
        Outcome(
            true,
            numbers: [
                "layer": Double(show.layer), "x": show.bounds.minX, "y": show.bounds.minY,
                "width": show.bounds.width, "height": show.bounds.height, "engineWindows": Double(engineWindows),
            ]))
    run.say("Show found: layer \(show.layer), \(described(show.bounds)).")

    let levels = level.map { [limitedLevel($0, named: named)] } ?? ladder(engineLayer: show.layer, named: named)
    try session.prepareWindow(level: levels[0])
    session.orderIn()
    var steps: [(level: Int, result: LevelResult)] = []
    for level in levels {
        session.setLevel(level)
        run.say("Level \(level)")
        var samples: [Stacking] = []
        let start = session.clock.steady
        while session.clock.steady - start < holdPerLevel {
            guard await session.pause() else { return }
            let windows = session.desktop.windows()
            guard showWindow(enginePID: enginePID, on: session.startDisplay, baseline: baseline, now: windows) != nil
            else { return try notMeasured(session, curtainRow, "the show disappeared") }
            guard case .show = session.current else {
                return try notMeasured(session, curtainRow, "the display went away")
            }
            samples.append(session.stackingNow(enginePID: enginePID, windows: windows))
        }
        let result = levelResult(samples)
        steps.append((level, result))
        try run.step(
            row: curtainRow,
            numbers: [
                "level": Double(level), "samples": Double(samples.count), "failedSamples": samples.failures,
                Record.othersAboveKey: samples.othersAbove,
            ], note: "level tried")
        if result == .clean { break }
    }
    session.finish()

    let best = ladderResult(steps)
    var numbers = ["engineLayer": Double(show.layer), "level": Double(best?.level ?? levels[levels.count - 1])]
    if case .othersAbove(let count) = best?.result { numbers[Record.othersAboveKey] = Double(count) }
    let aboveLimit = show.layer > limitedLevel(.max, named: named)
    try run.finish(
        curtainRow,
        Outcome(best != nil, numbers: numbers, note: aboveLimit ? "engine above the highest level we use" : ""))
    run.say(best.map { "Above the show at level \($0.level)." } ?? "No level was above the show.")
}

@MainActor
private func notMeasured(_ session: OutputSession, _ row: String, _ reason: String) throws {
    session.finish()
    try session.run.finish(row, Outcome(nil, note: "not measured: \(reason)"))
}

// MARK: Row 11

/// Seconds the show runs under the curtain before the owner is asked to end it.
private let showRuns = 5.0
/// Seconds without a show window after which the show has ended.
private let showGone = 2.0

@MainActor
public func cover(_ session: OutputSession, engine: Engine, enginePID: Int, level: Int) async throws {
    let run = session.run
    let baseline = session.desktop.windows()
    try session.prepareWindow(level: level)
    session.orderIn()
    let start = session.clock.steady
    run.say("Curtain up. \(startRequest(engine)) Then wait until you are asked to end it.")

    var samples: [Stacking] = []
    var aboveSince: Double?
    var longestAbove = 0.0
    var foundAt: Double?
    var lastSeen = start
    var asked = false
    var unfinished: String?

    while true {
        guard await session.pause() else {
            unfinished = "\(foundAt == nil ? "no show appeared" : "the show had not ended"), \(session.endedBy)"
            break
        }
        let now = session.clock.steady
        let windows = session.desktop.windows()
        guard case .show = session.current else {
            unfinished = "the display went away"
            break
        }
        let sample = session.stackingNow(enginePID: enginePID, windows: windows)
        samples.append(sample)
        if case .below(let engine, _) = sample, !engine.isEmpty {
            aboveSince = aboveSince ?? now
        } else if let since = aboveSince {
            longestAbove = max(longestAbove, now - since)
            aboveSince = nil
        }

        if showWindow(enginePID: enginePID, on: session.startDisplay, baseline: baseline, now: windows) != nil {
            lastSeen = now
            foundAt = foundAt ?? now
        }
        if let foundAt {
            if !asked, now - foundAt >= showRuns {
                asked = true
                run.say("Now end the show with Escape.")
            }
            if now - lastSeen >= showGone { break }
        } else if now - start >= showPatience {
            unfinished = "no show appeared"
            break
        }
    }
    if let since = aboveSince { longestAbove = max(longestAbove, session.clock.steady - since) }
    session.finish()

    let failed = levelResult(samples) == .failed && !samples.isEmpty
    let numbers = [
        "samples": Double(samples.count), "failedSamples": samples.failures,
        "longestAboveMs": longestAbove * 1000, Record.othersAboveKey: samples.othersAbove,
    ]
    // An engine seen above the curtain is a result, also if the run was cut short.
    let tool: Bool? = failed ? false : unfinished == nil ? true : nil
    let note = unfinished.map { failed ? $0 : "not measured: \($0)" } ?? ""
    try run.finish(engine.row(11), Outcome(tool, numbers: numbers, note: note))
}

// MARK: Row 10

private let fadeSeconds = 0.3
/// Seconds the curtain stays shown or hidden in each cycle.
private let holdPerChange = 1.0
/// Seconds a change may take before it counts as failed.
private let changePatience = 1.0
/// Seconds between two samples while a change is timed.
private let fineInterval = 0.005

@MainActor
public func reveal(
    _ session: OutputSession, engine: Engine, enginePID: Int, level: Int, method: RevealMethod, cycles: Int
) async throws {
    let run = session.run
    let row = engine.row(10)
    let baseline = session.desktop.windows()
    run.say(startRequest(engine))
    switch await waitForShow(session, engine: engine, enginePID: enginePID, baseline: baseline) {
    case .found(let show): run.say("Show found: layer \(show.layer), \(described(show.bounds)).")
    case .elsewhere: return try notMeasured(session, row, "the show is on another display")
    case .none: return try notMeasured(session, row, "no show appeared")
    case .interrupted: return
    }

    try session.prepareWindow(level: level)
    let duration = method == .fade ? fadeSeconds : 0
    if method != .order {
        session.setAlpha(0)
        session.orderIn()
    }
    func change(shown: Bool) {
        switch method {
        case .order: shown ? session.orderIn() : session.orderOut()
        case .alpha, .fade: session.setAlpha(shown ? 1 : 0, over: duration)
        }
    }

    enum Look { case matches(Stacking?), differs, lost(String), closed }
    /// One sample. Shown: ours is whole and the engine is not above. Hidden: nothing of ours is visible.
    func look(shown: Bool, after seconds: Double) async -> Look {
        guard await session.pause(seconds) else { return .closed }
        let windows = session.desktop.windows()
        guard showWindow(enginePID: enginePID, on: session.startDisplay, baseline: baseline, now: windows) != nil else {
            return .lost("the show disappeared")
        }
        guard case .show = session.current else { return .lost("the display went away") }
        guard shown else {
            return session.ourWindow(in: windows).map { $0.alpha == 0 } ?? true ? .matches(nil) : .differs
        }
        let sample = session.stackingNow(enginePID: enginePID, windows: windows)
        return levelResult([sample]) == .failed ? .differs : .matches(sample)
    }

    var slowest = [true: 0.0, false: 0.0]
    var othersAbove = 0
    var failures = 0
    var done = 0
    var ended: String?

    run: for _ in 0..<cycles {
        for shown in [true, false] {
            let start = session.clock.steady
            change(shown: shown)
            timing: while true {
                switch await look(shown: shown, after: fineInterval) {
                case .matches:
                    slowest[shown] = max(slowest[shown] ?? 0, session.clock.steady - start)
                    break timing
                case .differs:
                    guard session.clock.steady - start < changePatience + duration else {
                        failures += 1
                        break timing
                    }
                case .lost(let reason): return try notMeasured(session, row, reason)
                case .closed:
                    ended = session.endedBy
                    break run
                }
            }
            let held = session.clock.steady
            while session.clock.steady - held < holdPerChange {
                switch await look(shown: shown, after: OutputSession.interval) {
                case .matches(.below): othersAbove += 1
                case .matches: break
                case .differs: failures += 1
                case .lost(let reason): return try notMeasured(session, row, reason)
                case .closed:
                    ended = session.endedBy
                    break run
                }
            }
        }
        done += 1
    }
    session.finish()

    let numbers = [
        "cycles": Double(done), "showMsMax": (slowest[true] ?? 0) * 1000, "hideMsMax": (slowest[false] ?? 0) * 1000,
        "failedSamples": Double(failures), Record.othersAboveKey: Double(othersAbove),
    ]
    let tool: Bool? = failures > 0 ? false : ended == nil ? true : nil
    let note = ended.map { failures > 0 ? $0 : "not measured: \($0)" } ?? ""
    try run.finish(row, Outcome(tool, numbers: numbers, note: note))
}
