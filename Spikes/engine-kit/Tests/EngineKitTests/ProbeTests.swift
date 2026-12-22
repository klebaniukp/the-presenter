import CoreGraphics
import Foundation
import os
import Testing
@testable import EngineKit

private let main = DisplayInfo(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800))
private let right = DisplayInfo(id: 2, bounds: CGRect(x: 1000, y: 0, width: 1000, height: 800))

@Test(arguments: [
    ("inside main", CGRect(x: 10, y: 10, width: 100, height: 100), 1),
    ("across, mostly right", CGRect(x: 900, y: 0, width: 400, height: 100), 2),
    ("across, mostly main", CGRect(x: 700, y: 0, width: 400, height: 100), 1),
    ("off-screen", CGRect(x: 5000, y: 5000, width: 100, height: 100), nil),
    ("touching the edge only", CGRect(x: 2000, y: 0, width: 100, height: 100), nil),
] as [(String, CGRect, UInt32?)])
func windowBelongsToTheDisplayWithTheLargestOverlap(name: String, bounds: CGRect, expected: UInt32?) {
    #expect(WindowProbe.display(for: bounds, in: [main, right]) == expected)
}

@Test func windowIsReadFromTheSystemDictionary() {
    let bounds = CGRect(x: 1000, y: 0, width: 1000, height: 800)
    var info: [String: Any] = [
        kCGWindowNumber as String: 42, kCGWindowOwnerPID as String: 7, kCGWindowLayer as String: 1000,
        kCGWindowBounds as String: bounds.dictionaryRepresentation,
    ]
    #expect(WindowProbe.window(info, displays: [main, right])
        == WindowInfo(id: 42, pid: 7, layer: 1000, bounds: bounds, displayID: 2))
    info[kCGWindowBounds as String] = nil
    #expect(WindowProbe.window(info, displays: [main, right]) == nil)
}

@Test func processWithoutWindowsHasNone() {
    #expect(WindowProbe.windows(ofProcess: -1).isEmpty)
}

@Test(arguments: [([1, 1], false), ([1, 2], true)])
func focusIsComparedBeforeAndAfter(pids: [Int], changed: Bool) {
    let remaining = OSAllocatedUnfairLock(initialState: pids)
    let probe = FocusProbe { FrontmostApp(pid: remaining.withLock { $0.removeFirst() }, name: "app") }
    let (value, focus) = probe.around { "done" }
    #expect(value == "done")
    #expect(focus.before?.pid == pids[0])
    #expect(focus.after?.pid == pids[1])
    #expect(focus.changed == changed)
}
