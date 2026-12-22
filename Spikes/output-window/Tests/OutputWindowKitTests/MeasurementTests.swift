import CoreGraphics
import Foundation
import Testing

@testable import OutputWindowKit

/// Runs a command in a made-up world and returns the result record of each row, or the last
/// one if there is no result.
@MainActor
private func results(
    _ rows: [String], condition: String = "accessory", seconds: Int = 60, in world: World,
    _ body: @MainActor (OutputSession) async throws -> Void
) async throws -> [String: Record] {
    let sink = FakeSink()
    let session = try world.session(seconds: seconds, rows: rows, condition: condition, sink: sink)
    try? await measure(session, body)
    #expect(world.window?.isOnScreen != true)
    var last: [String: Record] = [:]
    for row in rows {
        let mine = sink.records.filter { $0.row == row && $0.fired == nil }
        #expect(mine.first?.note == "started")
        #expect(mine.count { $0.tool != nil } <= 1)
        #expect(mine.count > 1, "row \(row) has no closing record")
        #expect(mine.allSatisfy { $0.condition.name == condition })
        last[row] = mine.first { $0.tool != nil } ?? mine.last
    }
    return last
}

// MARK: Ladder

@MainActor
private func ladderRun(
    level: Int? = nil, seconds: Int = 60, in world: World
) async throws -> (show: Record, curtain: Record) {
    let last = try await results(["8K", "9K"], seconds: seconds, in: world) { session in
        try await climb(session, engine: .keynote, enginePID: enginePID, level: level, named: namedLevels)
    }
    return (try #require(last["8K"]), try #require(last["9K"]))
}

@MainActor
private func worldWithShow(layer: Int, from: Double = 1) -> World {
    let world = World()
    world.at(from) { world.others.append(engineShow(layer: layer)) }
    return world
}

@MainActor
@Test func theLadderStopsAtTheFirstCleanLevel() async throws {
    let world = worldWithShow(layer: 1000)
    // The engine jumps in front whenever it can, except above 1001.
    var levels: [Int] = []
    for tenth in 11...300 {
        world.at(Double(tenth) / 10) {
            guard let level = world.window?.level, world.window?.isOnScreen == true else { return }
            if levels.last != level { levels.append(level) }
            world.others.removeAll { $0.pid == enginePID }
            world.others.append(engineShow(layer: level == 1000 ? 1001 : 1000))
        }
    }
    let (show, curtain) = try await ladderRun(in: world)
    #expect(show.tool == true)
    #expect(show.numbers["layer"] == 1000)
    #expect(curtain.tool == true)
    #expect(curtain.numbers["level"] == 1001)
    #expect(levels == [1000, 1001])
}

@MainActor
@Test func oneSampleWithTheEngineAboveFailsTheLevel() async throws {
    let world = worldWithShow(layer: 0)
    world.at(2.5) { world.others.append(engineShow(layer: 6000, id: 51)) }
    world.at(2.55) { world.others.removeAll { $0.id == 51 } }
    let (_, curtain) = try await ladderRun(in: world)
    #expect(curtain.tool == true)
    #expect(curtain.numbers["level"] == 1)
}

@MainActor
@Test func otherAppsAboveMakeTheLadderGoOnAndOtherwiseACaveat() async throws {
    let menuBar = Window(id: 60, pid: 200, layer: 50, bounds: CGRect(x: 0, y: 0, width: 2560, height: 30), alpha: 1)
    let covered = worldWithShow(layer: 25)
    covered.others.append(menuBar)
    let (_, clean) = try await ladderRun(in: covered)
    #expect(clean.numbers["level"] == 101)
    #expect(clean.numbers[Record.othersAboveKey] == nil)

    let stubborn = worldWithShow(layer: 25)
    stubborn.others.append(Window(id: 60, pid: 200, layer: 9000, bounds: menuBar.bounds, alpha: 1))
    let (_, caveat) = try await ladderRun(in: stubborn)
    #expect(caveat.tool == true)
    #expect(caveat.numbers["level"] == 25)
    #expect(try #require(caveat.numbers[Record.othersAboveKey]) > 0)
}

@MainActor
@Test func anEngineAboveTheLimitFailsAfterOneLevel() async throws {
    let world = worldWithShow(layer: 5002)
    let (_, curtain) = try await ladderRun(in: world)
    #expect(curtain.tool == false)
    #expect(curtain.numbers["level"] == 5001)
    #expect(curtain.numbers["engineLayer"] == 5002)
    #expect(curtain.note == "engine above the highest level we use")
}

@MainActor
@Test(arguments: [(1000, 1000), (9999, 5001)])
func aGivenLevelIsTheOnlyOneTried(level: Int, used: Int) async throws {
    let world = worldWithShow(layer: 1000)
    let (_, curtain) = try await ladderRun(level: level, in: world)
    #expect(curtain.tool == true)
    #expect(curtain.numbers["level"] == Double(used))
    #expect(world.time < 5)
}

@MainActor
@Test func aVanishedShowIsNotMeasured() async throws {
    let world = worldWithShow(layer: 1000)
    world.at(2) { world.others.removeAll { $0.pid == enginePID } }
    let (show, curtain) = try await ladderRun(in: world)
    #expect(show.tool == true)
    #expect(curtain.tool == nil)
    #expect(curtain.note == "not measured: the show disappeared")
}

@MainActor
@Test func aLadderCutShortIsNotMeasured() async throws {
    let world = worldWithShow(layer: 1000)
    world.at(2) { world.hotKey?() }
    let (_, curtain) = try await ladderRun(in: world)
    #expect(curtain.tool == nil)
    #expect(curtain.note == "not measured: ended by key")
}

@MainActor
@Test func withoutAShowNoWindowAppears() async throws {
    let world = World()
    let (show, curtain) = try await ladderRun(in: world)
    #expect(show.tool == nil && curtain.tool == nil)
    #expect(show.note == "not measured: no show appeared")
    #expect(abs(world.time - 60) < 0.2)
    #expect(world.window == nil)

    let elsewhere = World()
    elsewhere.at(1) { elsewhere.others.append(engineShow(layer: 1000, on: second)) }
    let (wrong, unmeasured) = try await ladderRun(in: elsewhere)
    #expect(wrong.tool == false)
    #expect(unmeasured.tool == nil)
    #expect(elsewhere.window == nil)
}

@MainActor
@Test func aRefusalDuringTheRunStillEndsEveryRow() async throws {
    let world = worldWithShow(layer: 1000)
    world.at(0.5) { world.others = [] }
    let (show, curtain) = try await ladderRun(in: world)
    #expect(show.tool == true)
    #expect(curtain.tool == nil)
    #expect(world.window == nil)
}

// MARK: Pin

@MainActor
private func pinRun(_ step: PinStep, seconds: Int = 10, in world: World) async throws -> Record {
    let last = try await results([step.row], condition: "accessory/\(step.rawValue)", seconds: seconds, in: world) {
        try await pin($0, step: step, level: 1000)
    }
    return try #require(last[step.row])
}

struct PinCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var step = PinStep.still
    var script: @Sendable @MainActor (World) -> Void = { _ in }
    let tool: Bool?
}

private let newMonitor = Display(id: 8, uuid: "uuid-C", bounds: target.bounds, mirrored: false)
private let sameWithNewID = Display(id: 7, uuid: "uuid-A", bounds: target.bounds, mirrored: false)
private let mirrored = Display(id: 1, uuid: "uuid-A", bounds: target.bounds, mirrored: true)

@MainActor
@Test(arguments: [
    PinCase(testDescription: "nothing happens", tool: true),
    PinCase(
        testDescription: "one engine-like window above is another app: a pass",
        script: { world in
            world.at(3) {
                world.others.append(Window(id: 70, pid: 200, layer: 2000, bounds: target.bounds, alpha: 1))
            }
        }, tool: true),
    PinCase(
        testDescription: "our window moves for one sample",
        script: { world in
            world.at(3) { world.window?.setFrame(second.bounds) }
            world.at(3.05) { world.window?.setFrame(target.bounds) }
        }, tool: false),
    PinCase(
        testDescription: "our window turns transparent",
        script: { world in world.at(3) { world.window?.setAlpha(0.5, over: 0) } },
        tool: false),
    PinCase(
        testDescription: "our window vanishes", script: { world in world.at(3) { world.window?.orderOut() } },
        tool: false),
    PinCase(
        testDescription: "the display goes away", script: { world in world.at(3) { world.connected = [second] } },
        tool: nil),
    PinCase(testDescription: "Finder: focus kept", step: .finder, tool: true),
    PinCase(
        testDescription: "Finder: the owner switches later", step: .finder,
        script: { world in world.at(3) { world.frontmost = 500 } }, tool: true),
    PinCase(
        testDescription: "Finder: we take the focus", step: .finder,
        script: { world in world.at(0.04) { world.frontmost = ourPID } }, tool: false),
    PinCase(testDescription: "not unplugged", step: .replug, tool: nil),
    PinCase(
        testDescription: "replugged with a new id", step: .replug,
        script: { world in
            world.at(2) { world.connected = [second] }
            world.at(5) { world.connected = [second, sameWithNewID] }
        }, tool: true),
    PinCase(
        testDescription: "not plugged in again", step: .replug,
        script: { world in world.at(2) { world.connected = [second] } }, tool: nil),
    PinCase(
        testDescription: "returned with another UUID", step: .replug,
        script: { world in
            world.at(2) { world.connected = [second] }
            world.at(5) { world.connected = [second, newMonitor] }
        }, tool: false),
    PinCase(
        testDescription: "mirroring on and off", step: .mirror,
        script: { world in
            world.at(2) { world.connected = [mirrored, second] }
            world.at(5) { world.connected = [target, second] }
        }, tool: true),
    PinCase(testDescription: "mirroring never on", step: .mirror, tool: nil),
    PinCase(
        testDescription: "lid: target left alone", step: .lid,
        script: { world in
            world.at(2) { world.connected = [target] }
            world.at(5) { world.connected = [target, second] }
        }, tool: true),
    PinCase(
        testDescription: "slept, displays unchanged", step: .sleep,
        script: { world in world.at(2) { world.advance(4) } }, tool: true),
])
func pinning(_ test: PinCase) async throws {
    let world = World()
    test.script(world)
    let record = try await pinRun(test.step, in: world)
    #expect(record.tool == test.tool, "\(record.note)")
}

@MainActor
@Test func theReturnOfADisplayIsTimed() async throws {
    let world = World()
    world.at(2) { world.connected = [second] }
    world.at(5) { world.connected = [second, sameWithNewID] }
    let record = try await pinRun(.replug, in: world)
    #expect(record.numbers["idChanged"] == 1)
    #expect(record.numbers["changes"] == 2)
    #expect(try #require(record.numbers["returnMs"]) <= 100)
}

// MARK: Cover

@MainActor
private func coverRun(seconds: Int = 60, in world: World) async throws -> Record {
    let last = try await results(["11P"], seconds: seconds, in: world) {
        try await cover($0, engine: .powerpoint, enginePID: enginePID, level: 1000)
    }
    return try #require(last["11P"])
}

@MainActor
private func removeEngine(_ world: World) { world.others.removeAll { $0.pid == enginePID } }

@MainActor
@Test func theCurtainHolds() async throws {
    let world = worldWithShow(layer: 500, from: 3)
    world.at(12) { removeEngine(world) }
    let record = try await coverRun(in: world)
    #expect(record.tool == true)
    #expect(record.numbers["longestAboveMs"] == 0)
    #expect(abs(world.time - 14) < 0.2)
}

@MainActor
@Test func theEngineShowsThroughForAMoment() async throws {
    let world = worldWithShow(layer: 500, from: 3)
    world.at(4) { world.others.append(engineShow(layer: 6000, id: 51)) }
    world.at(4.5) { world.others.removeAll { $0.id == 51 } }
    world.at(12) { removeEngine(world) }
    let record = try await coverRun(in: world)
    #expect(record.tool == false)
    #expect(abs(try #require(record.numbers["longestAboveMs"]) - 500) < 60)
}

@MainActor
@Test func aCoverRunWithoutTheWholeShowIsNotMeasured() async throws {
    let neverStarted = World()
    #expect(try await coverRun(seconds: 300, in: neverStarted).tool == nil)
    #expect(abs(neverStarted.time - 60) < 0.2)

    let neverEnded = try await coverRun(in: worldWithShow(layer: 500))
    #expect(neverEnded.tool == nil)
    #expect(neverEnded.note == "not measured: the show had not ended, ended by time")

    let seen = worldWithShow(layer: 6000)
    #expect(try await coverRun(in: seen).tool == false)
}

// MARK: Reveal

@MainActor
private func revealRun(_ method: RevealMethod, cycles: Int = 3, in world: World) async throws -> Record {
    let last = try await results(["10K"], condition: "accessory/\(method.rawValue)", in: world) {
        try await reveal($0, engine: .keynote, enginePID: enginePID, level: 1000, method: method, cycles: cycles)
    }
    return try #require(last["10K"])
}

@MainActor
@Test(arguments: RevealMethod.allCases)
func revealing(method: RevealMethod) async throws {
    let world = worldWithShow(layer: 1000)
    let record = try await revealRun(method, in: world)
    #expect(record.tool == true)
    #expect(record.numbers["cycles"] == 3)
    #expect(world.count("front") == (method == .order ? 3 : 1))

    #expect(try await revealRun(method, in: worldWithShow(layer: 2000)).tool == false)

    let vanished = worldWithShow(layer: 1000)
    vanished.at(3) { removeEngine(vanished) }
    let lost = try await revealRun(method, in: vanished)
    #expect(lost.tool == nil)
    #expect(lost.note == "not measured: the show disappeared")

    let cut = worldWithShow(layer: 1000)
    cut.at(3) { cut.doubleClick?() }
    let short = try await revealRun(method, in: cut)
    #expect(short.tool == nil)
    #expect(short.note == "not measured: ended by mouse")
}

@MainActor
@Test(arguments: RevealMethod.allCases)
func revealCyclesDoNotExtendTheLimit(method: RevealMethod) async throws {
    let world = worldWithShow(layer: 1000)
    #expect(try await revealRun(method, cycles: 100, in: world).note == "not measured: ended by time")
    // The show starts after 1 s, and the limit of 60 s with it.
    #expect(abs(world.time - 61) < 0.2)
}

/// Covers the whole target from the start: a maximised editor or a show that is already running.
private let alreadyThere = engineShow(layer: 0, id: 40)

@MainActor
@Test(arguments: RevealMethod.allCases)
func revealAcceptsOnlyAShowStartedAfterwards(method: RevealMethod) async throws {
    let noShow = World()
    noShow.others.append(alreadyThere)
    let nothing = try await revealRun(method, in: noShow)
    #expect(nothing.tool == nil)
    #expect(nothing.note == "not measured: no show appeared")
    #expect(abs(noShow.time - 60) < 0.2)
    #expect(noShow.window == nil)

    let started = worldWithShow(layer: 1000)
    started.others.append(alreadyThere)
    #expect(try await revealRun(method, in: started).tool == true)
    #expect(started.time > 1)

    let ended = worldWithShow(layer: 1000)
    ended.others.append(alreadyThere)
    ended.at(3) { ended.others.removeAll { $0.id == 50 } }
    let lost = try await revealRun(method, in: ended)
    #expect(lost.tool == nil)
    #expect(lost.note == "not measured: the show disappeared")
}
