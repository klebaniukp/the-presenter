import CoreGraphics
import Testing

@testable import OutputWindowKit

private let engine = 100
private let other = 200
private let us = 300
private let terminal = 400

/// The main display, 2560 x 1440, and a second one to its right.
private let target = Display(
    id: 1, uuid: "uuid-A", bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), mirrored: false)
private let second = Display(
    id: 2, uuid: "uuid-B", bounds: CGRect(x: 2560, y: 0, width: 1920, height: 1080), mirrored: false)
private let mirroredTarget = Display(id: 1, uuid: "uuid-A", bounds: target.bounds, mirrored: true)

private let full = target.bounds
private let maximised = CGRect(x: 0, y: 25, width: 2560, height: 1415)
private let half = CGRect(x: 0, y: 0, width: 1280, height: 1440)
private let elsewhere = CGRect(x: 2600, y: 40, width: 800, height: 600)

private func window(
    _ id: Int, pid: Int = other, layer: Int = 0, _ bounds: CGRect = full, alpha: Double = 1
) -> Window {
    Window(id: id, pid: pid, layer: layer, bounds: bounds, alpha: alpha)
}

struct PlacementCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let displays: [Display]
    let expected: Placement
}

private let returned = Display(id: 7, uuid: "uuid-A", bounds: target.bounds, mirrored: false)
private let moved = Display(
    id: 1, uuid: "uuid-A", bounds: CGRect(x: -2560, y: 100, width: 2560, height: 1440), mirrored: false)

@Test(arguments: [
    PlacementCase(testDescription: "present", displays: [target, second], expected: .show(on: target)),
    PlacementCase(
        testDescription: "missing", displays: [second], expected: .hide(reason: "the target display is not connected")),
    PlacementCase(
        testDescription: "no display", displays: [], expected: .hide(reason: "the target display is not connected")),
    PlacementCase(
        testDescription: "returned with a new id", displays: [second, returned], expected: .show(on: returned)),
    PlacementCase(
        testDescription: "mirrored", displays: [mirroredTarget, second],
        expected: .hide(reason: "the target display is mirrored")),
    PlacementCase(testDescription: "moved", displays: [moved, second], expected: .show(on: moved)),
    PlacementCase(
        testDescription: "only display", displays: [target], expected: .hide(reason: "the target is the only display")),
])
func placementOfTheWindow(_ test: PlacementCase) {
    #expect(placement(target: "uuid-A", displays: test.displays) == test.expected)
}

private func terminalWindow(_ id: Int, _ bounds: CGRect = elsewhere, layer: Int = 0, alpha: Double = 1) -> Window {
    window(id, pid: terminal, layer: layer, bounds, alpha: alpha)
}

struct SafetyCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var uuid = "uuid-A"
    var displays = [target, second]
    var windows = [terminalWindow(1)]
    var pid: Int? = terminal
    /// Nil: accepted.
    var refusal: Refusal?
}

@Test(arguments: [
    SafetyCase(testDescription: "accepted, target is the main display"),
    SafetyCase(testDescription: "unknown display", uuid: "uuid-C", refusal: .unknownDisplay),
    SafetyCase(testDescription: "only display", displays: [target], refusal: .onlyDisplay),
    SafetyCase(testDescription: "mirrored", displays: [mirroredTarget, second], refusal: .mirrored),
    SafetyCase(
        testDescription: "Terminal on the target", windows: [terminalWindow(1, half)], refusal: .terminalOnTarget),
    SafetyCase(
        testDescription: "only the second Terminal window is on the target",
        windows: [terminalWindow(1), terminalWindow(2, half)], refusal: .terminalOnTarget),
    SafetyCase(
        testDescription: "Terminal reaching into the target",
        windows: [terminalWindow(1, CGRect(x: 2550, y: 40, width: 800, height: 600))], refusal: .terminalOnTarget),
    SafetyCase(
        testDescription: "Terminal touching the edge",
        windows: [terminalWindow(1, CGRect(x: 2560, y: 0, width: 800, height: 600))]),
    SafetyCase(
        testDescription: "small window of another app in front",
        windows: [window(3, CGRect(x: 10, y: 40, width: 40, height: 20)), terminalWindow(1)]),
    SafetyCase(
        testDescription: "invisible and other-layer Terminal windows are ignored",
        windows: [terminalWindow(2, half, alpha: 0), terminalWindow(3, half, layer: 25), terminalWindow(1)]),
    SafetyCase(testDescription: "no window", windows: [], refusal: .terminalNotFound),
    SafetyCase(testDescription: "no window of that app", windows: [window(1, elsewhere)], refusal: .terminalNotFound),
    SafetyCase(
        testDescription: "no visible layer-0 window",
        windows: [terminalWindow(1, alpha: 0), terminalWindow(2, layer: 25)], refusal: .terminalNotFound),
    SafetyCase(testDescription: "no frontmost app", pid: nil, refusal: .terminalNotFound),
])
func safety(_ test: SafetyCase) {
    let result = Result { () throws(Refusal) -> Display in
        try safetyCheck(target: test.uuid, displays: test.displays, windows: test.windows, terminalPID: test.pid)
    }
    #expect(result == test.refusal.map { .failure($0) } ?? .success(target))
}

struct StackingCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var enginePID: Int? = engine
    let windows: [Window]
    let expected: Stacking
}

private let ourWindow = window(9, pid: us, layer: 1000)
private let engineWindow = window(1, pid: engine)
private let otherWindow = window(2, layer: 25, CGRect(x: 0, y: 0, width: 2560, height: 25))
/// Exactly 1% of the target.
private let onePercent = window(3, CGRect(x: 0, y: 0, width: 256, height: 144))
private let underOnePercent = window(3, CGRect(x: 0, y: 0, width: 255, height: 144))

@Test(arguments: [
    StackingCase(testDescription: "top", windows: [ourWindow, engineWindow], expected: .top),
    StackingCase(
        testDescription: "engine above", windows: [engineWindow, ourWindow],
        expected: .below(engine: [engineWindow], others: [])),
    StackingCase(
        testDescription: "other app above", windows: [otherWindow, ourWindow],
        expected: .below(engine: [], others: [otherWindow])),
    StackingCase(
        testDescription: "both above", windows: [otherWindow, engineWindow, ourWindow],
        expected: .below(engine: [engineWindow], others: [otherWindow])),
    StackingCase(
        testDescription: "no engine", enginePID: nil, windows: [engineWindow, ourWindow],
        expected: .below(engine: [], others: [engineWindow])),
    StackingCase(
        testDescription: "invisible above", windows: [window(1, pid: engine, alpha: 0), ourWindow], expected: .top),
    StackingCase(
        testDescription: "on the other display", windows: [window(1, pid: engine, elsewhere), ourWindow], expected: .top
    ),
    StackingCase(
        testDescription: "1% above", windows: [onePercent, ourWindow],
        expected: .below(engine: [], others: [onePercent])),
    StackingCase(testDescription: "under 1% above", windows: [underOnePercent, ourWindow], expected: .top),
    StackingCase(testDescription: "ours not listed", windows: [engineWindow], expected: .notListed),
])
func stackingOfWindows(_ test: StackingCase) {
    #expect(stacking(ours: 9, enginePID: test.enginePID, on: target, windows: test.windows) == test.expected)
}

struct ShowCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var baseline: [Window] = []
    let now: [Window]
    /// Nil: no show window.
    let id: Int?
}

private let editor = window(1, pid: engine, maximised)

@Test(arguments: [
    ShowCase(testDescription: "maximised editor in the baseline", baseline: [editor], now: [editor], id: nil),
    ShowCase(testDescription: "new window", baseline: [editor], now: [window(2, pid: engine), editor], id: 2),
    ShowCase(
        testDescription: "new window behind the editor", baseline: [editor], now: [editor, window(2, pid: engine)],
        id: 2),
    ShowCase(
        testDescription: "frontmost of two new windows", now: [window(3, pid: engine), window(2, pid: engine)], id: 3),
    ShowCase(
        testDescription: "reused window that grew", baseline: [window(1, pid: engine, half)],
        now: [window(1, pid: engine)], id: 1),
    ShowCase(
        testDescription: "reused window that became visible", baseline: [window(1, pid: engine, alpha: 0)],
        now: [window(1, pid: engine)], id: 1),
    ShowCase(testDescription: "invisible new window", now: [window(2, pid: engine, alpha: 0)], id: nil),
    ShowCase(testDescription: "too small", now: [window(2, pid: engine, half)], id: nil),
    ShowCase(testDescription: "wrong display", now: [window(2, pid: engine, second.bounds)], id: nil),
    ShowCase(testDescription: "another app", now: [window(2)], id: nil),
])
func findingTheShowWindow(_ test: ShowCase) {
    let found = showWindow(enginePID: engine, on: target, baseline: test.baseline, now: test.now)
    #expect(found?.id == test.id)
}

/// Made-up levels in the order of the real ones: status, pop-up, screen saver, shielding.
private let named = [25, 101, 1000, 5000]

@Test(arguments: [
    (0, [0, 1, 25, 101, 1000, 5000]),
    (25, [25, 26, 101, 1000, 5000]),
    (1000, [1000, 1001, 5000]),
    (5000, [5000, 5001]),
    (5001, [5001]),
    (5002, [5001]),
])
func levelsToTry(engineLayer: Int, expected: [Int]) {
    #expect(ladder(engineLayer: engineLayer, named: named) == expected)
}

struct LevelCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let samples: [Stacking]
    let expected: LevelResult
}

private let engineAbove = Stacking.below(engine: [engineWindow], others: [])
private let otherAbove = Stacking.below(engine: [], others: [otherWindow])

@Test(arguments: [
    LevelCase(testDescription: "all top", samples: [.top, .top], expected: .clean),
    LevelCase(testDescription: "one engine sample", samples: [.top, engineAbove, .top], expected: .failed),
    LevelCase(testDescription: "not listed", samples: [.top, .notListed], expected: .failed),
    LevelCase(testDescription: "others only", samples: [otherAbove, .top, otherAbove], expected: .othersAbove(2)),
    LevelCase(testDescription: "others, then the engine", samples: [otherAbove, engineAbove], expected: .failed),
    LevelCase(testDescription: "no samples", samples: [], expected: .failed),
])
func oneLevel(_ test: LevelCase) {
    #expect(levelResult(test.samples) == test.expected)
}

struct LadderCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let steps: [(level: Int, result: LevelResult)]
    /// Nil: every level failed.
    let level: Int?
    var result: LevelResult? = .clean
}

@Test(arguments: [
    LadderCase(
        testDescription: "others at 25, clean at 1000", steps: [(25, .othersAbove(3)), (1000, .clean)], level: 1000),
    LadderCase(testDescription: "lowest clean", steps: [(25, .failed), (101, .clean), (1000, .clean)], level: 101),
    LadderCase(
        testDescription: "others only everywhere",
        steps: [(25, .failed), (101, .othersAbove(4)), (1000, .othersAbove(1))], level: 101, result: .othersAbove(4)),
    LadderCase(testDescription: "all failed", steps: [(25, .failed), (1000, .failed)], level: nil, result: nil),
    LadderCase(testDescription: "no level tried", steps: [], level: nil, result: nil),
])
func wholeLadder(_ test: LadderCase) {
    let found = ladderResult(test.steps)
    #expect(found?.level == test.level)
    #expect(found?.result == test.result)
}

@Test(arguments: Exit.allCases)
func anExitIsProvenOnlyByItself(exit: Exit) {
    #expect(safetyResult(expected: exit, fired: exit, windowListed: false))
    #expect(!safetyResult(expected: exit, fired: exit, windowListed: true))
    #expect(!safetyResult(expected: exit, fired: nil, windowListed: false))
    for other in Exit.allCases where other != exit {
        #expect(!safetyResult(expected: exit, fired: other, windowListed: false))
    }
}

@Test func theExitsAreNamedAsOnTheCommandLine() {
    #expect(Exit.allCases.map(\.rawValue) == ["key", "mouse", "time", "control-c", "hangup", "stuck"])
}
