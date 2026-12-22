public enum Placement: Equatable, Sendable {
    case show(on: Display)
    case hide(reason: String)
}

/// Where the output window belongs now. Depends only on its input, so running it again is harmless.
public func placement(target uuid: String, displays: [Display]) -> Placement {
    guard let display = displays.first(where: { $0.uuid == uuid }) else {
        return .hide(reason: "the target display is not connected")
    }
    // With the lid closed, Terminal moves to the display that is left.
    guard displays.count > 1 else { return .hide(reason: "the target is the only display") }
    guard !display.mirrored else { return .hide(reason: "the target display is mirrored") }
    return .show(on: display)
}

public enum Refusal: Error, Equatable {
    case unknownDisplay, onlyDisplay, mirrored, terminalOnTarget, terminalNotFound
}

/// Refuses to show a window that could cover the Terminal the tool is stopped from.
/// `terminalPID` is the frontmost app when the command started. Every visible layer-0 window of it
/// counts, and any overlap with the target refuses.
public func safetyCheck(
    target: String, displays: [Display], windows: [Window], terminalPID: Int?
) throws(Refusal) -> Display {
    guard let display = displays.first(where: { $0.uuid == target }) else { throw .unknownDisplay }
    guard displays.count > 1 else { throw .onlyDisplay }
    guard !display.mirrored else { throw .mirrored }
    let terminal = windows.filter { $0.pid == terminalPID && $0.layer == 0 && $0.alpha > 0 }
    guard !terminal.isEmpty else { throw .terminalNotFound }
    guard !terminal.contains(where: { coverage($0.bounds, of: display.bounds) > 0 }) else { throw .terminalOnTarget }
    return display
}
