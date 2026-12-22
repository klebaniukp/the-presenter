import AppKit
import OutputWindowKit

/// Every command that shows a window. Returns only if it was refused; otherwise the process ends in here.
@MainActor
func runWindowCommand(_ command: Command) throws -> Int32 {
    let options: WindowOptions
    let rows: [String]
    let condition: Condition
    var engine: Engine?
    var size = OutputSession.Size.full
    var isSafety = false
    var askCapture: Bool?
    switch command {
    case .safety(let exit, let window):
        (options, rows) = (window, ["0"])
        condition = Condition(name: "\(window.policy.rawValue)/\(exit.rawValue)")
        size = .centered(CGSize(width: 480, height: 270))
        isSafety = true
    case .pin(let step, let window):
        (options, rows) = (window, [step.row])
        condition = Condition(name: "\(window.policy.rawValue)/\(step.rawValue)")
    case .ladder(let app, let level, let window):
        (options, rows, engine) = (window, [app.row(8), app.row(9)], app)
        condition = Condition(name: window.policy.rawValue, level: level.map(limited))
    case .cover(let app, let level, let window):
        (options, rows, engine) = (window, [app.row(11)], app)
        condition = Condition(name: window.policy.rawValue, level: limited(level))
    case .reveal(let app, let level, let method, _, let window):
        (options, rows, engine) = (window, [app.row(10)], app)
        condition = Condition(name: "\(window.policy.rawValue)/\(method.rawValue)", level: limited(level))
    case .capture(let app, let level, let output, let ask, let window):
        (options, rows, engine) = (window, [app.row(13), app.row(14), app.row(15)], app)
        condition = Condition(name: "\(window.policy.rawValue)/\(output.rawValue)", level: limited(level))
        size = output.size
        askCapture = ask
    case .help, .displays, .table, .selfCheck, .note:
        preconditionFailure("not a window command")
    }

    // Read first: the owner has just pressed Return, so this is Terminal.
    let desktop = SystemDesktop()
    let terminalPID = desktop.frontmostPID()
    let application = NSApplication.shared
    guard let target = displayUUID(options.display, in: desktop.displays()) else {
        printError(explanation(.unknownDisplay))
        return 2
    }

    // Before any session or window. Without the permission nothing of ScreenCaptureKit is reached.
    var capturing: (permit: CapturePermit, stream: ScreenStream)?
    var picture: PictureView?
    if let askCapture {
        let status = try withCapturePermission(
            ScreenPermission(), ask: askCapture, say: { print($0) },
            makeRun: {
                let log = try RunLog(directory: runs, command: "capture-permission")
                return try Run(rows: ["16"], condition: Condition(name: ""), sink: log, say: { print($0) })
            },
            then: { permit in
                let view = PictureView()
                picture = view
                capturing = (permit, ScreenStream(picture: view))
                return 0
            })
        guard status == 0 else { return status }
    }

    let session: OutputSession
    do {
        session = try OutputSession(
            target: target, limit: options.limit,
            purpose: isSafety
                ? .safety : .measuring(options.policy, records: try RunLog.read(directory: runs).records),
            size: size, terminalPID: terminalPID,
            surroundings: OutputSession.Surroundings(
                desktop: desktop, clock: SystemClock(), sources: SystemExits(),
                makeWindow: { onDoubleClick in PanelWindow(picture: picture, onDoubleClick: onDoubleClick) }),
            makeRun: {
                let log = try RunLog(directory: runs, command: commandName)
                return try Run(rows: rows, condition: condition, sink: log, say: { print($0) })
            })
    } catch let refusal as SessionRefusal {
        printError(explanation(refusal))
        return 2
    } catch is HotKeyUnavailable {
        printError("Control-Option-Command-Q could not be registered, so no window is shown")
        return 1
    }

    // From here on the exits are armed, and the process has to end by itself.
    guard application.setActivationPolicy(options.policy == .accessory ? .accessory : .regular) else {
        try end(session, reason: "the activation policy could not be set")
    }
    var enginePID = 0
    if let engine {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: engine.bundleID).first else {
            try end(session, reason: "\(engine.name) is not running; open the deck first")
        }
        enginePID = Int(running.processIdentifier)
    }
    DisplayWatch.start(session)
    // Otherwise macOS may slow down the timers of an app in the background.
    let activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "output window test")
    // `stuck` and `hangup` leave no chance to print it afterwards.
    if isSafety { printNotes(session.run) }

    Task { @MainActor in
        var code: Int32 = 0
        do {
            try await measure(session) { session in
                try await perform(command, session: session, enginePID: enginePID, capturing: capturing)
            }
            code = isSafety || session.run.measured ? 0 : 1
        } catch let refusal as SessionRefusal {
            printError(explanation(refusal))
            code = 2
        } catch {
            printError("\(error)")
            code = 1
        }
        if !isSafety { printOutcomes(session.run) }
        ProcessInfo.processInfo.endActivity(activity)
        exit(code)
    }
    application.run()
    return 1
}

@MainActor
private func perform(
    _ command: Command, session: OutputSession, enginePID: Int,
    capturing: (permit: CapturePermit, stream: ScreenStream)?
) async throws {
    switch command {
    case .safety(let exit, let options):
        // Bounded, so that the window closes even if the watchdog should fail.
        try await safety(session, expected: exit, level: screenSaverLevel) {
            print("Main thread blocked on purpose.")
            Thread.sleep(forTimeInterval: Double(options.limit.seconds + 10))
        }
    case .pin(let step, _):
        try await pin(session, step: step, level: screenSaverLevel)
    case .ladder(let engine, let level, _):
        try await climb(session, engine: engine, enginePID: enginePID, level: level, named: namedLevels)
    case .cover(let engine, let level, _):
        try await cover(session, engine: engine, enginePID: enginePID, level: limited(level))
    case .reveal(let engine, let level, let method, let cycles, _):
        try await reveal(
            session, engine: engine, enginePID: enginePID, level: limited(level), method: method, cycles: cycles)
    case .capture(let engine, let level, _, _, _):
        guard let capturing else { preconditionFailure("capture without permission") }
        try await capture(
            session, engine: engine, enginePID: enginePID, level: limited(level), permit: capturing.permit,
            stream: capturing.stream, scale: pixelScale(of: session.startDisplay.id), framesIn: runs)
    case .help, .displays, .table, .selfCheck, .note:
        preconditionFailure("not a window command")
    }
}

private func limited(_ level: Int) -> Int { limitedLevel(level, named: namedLevels) }

/// Ends the process before any window was made.
@MainActor
private func end(_ session: OutputSession, reason: String) throws -> Never {
    printError(reason)
    try session.abandon(reason: reason)
    exit(1)
}

@MainActor
private func printOutcomes(_ run: Run) {
    for row in run.rows {
        guard let outcome = run.outcomes[row] else { continue }
        let result = outcome.tool.map { $0 ? "passed" : "failed" } ?? "no result"
        let numbers = outcome.numbers.sorted { $0.key < $1.key }.map { "\($0.key)=\(Int($0.value.rounded()))" }
        print("row \(row): \(result) \(numbers.joined(separator: ", ")) \(outcome.note)")
    }
    printNotes(run)
}

@MainActor
private func printNotes(_ run: Run) {
    print("Answer before the next run:")
    for command in run.noteCommands { print("  \(command)") }
}

private func explanation(_ refusal: SessionRefusal) -> String {
    switch refusal {
    case .unsafe(let reason): explanation(reason)
    case .exitsNotProven(let names):
        "refused: prove every way out first. Missing in row 0: \(names.joined(separator: ", ")). "
            + "Run `safety --exit …`, then `note 0 yes|no`, for each"
    }
}

private func explanation(_ refusal: Refusal) -> String {
    switch refusal {
    case .unknownDisplay: "refused: no such display; see `displays`"
    case .onlyDisplay: "refused: the target is the only display, so Terminal would be covered"
    case .mirrored: "refused: the target display is mirrored, so Terminal would be covered"
    case .terminalOnTarget: "refused: Move all Terminal windows to the other display"
    case .terminalNotFound: "refused: no Terminal window found. Move all Terminal windows to the other display"
    }
}
