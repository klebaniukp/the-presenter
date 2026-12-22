import Testing
@testable import PresenterCore

// Seeded random walks over the reducer. A failure names the policy, guard, seed and step: the same four replay it.

private let seeds: Range<UInt64> = 0..<300
private let stepsPerWalk = 80

private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &self) < percent }
    mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &self)] }
}

struct WalkConfig: Sendable, CustomTestStringConvertible {
    let policy: EndOfDeckPolicy
    let guardOn: Bool
    var testDescription: String { "\(policy.rawValue), guard \(guardOn ? "on" : "off")" }
}

private let configs = EndOfDeckPolicy.allCases.flatMap { policy in
    [true, false].map { WalkConfig(policy: policy, guardOn: $0) }
}

// MARK: - Random shows and events

private let video = Item(title: "V", kind: .video, source: SourceFile(originalPath: "/decks/V"), libraryPath: "items/V",
                         safeMode: SafeModeAssets(directory: "items/V/safe", slideCount: 10))
private let decks: [Item] = [.A, .B, .C, video]
private let pool: [Item] = [.L, .S] + decks

/// The item as it is, or without safe-mode assets, with other ones, at another path, with its own policy, with
/// speaker notes or of another kind.
private func variant(_ item: Item, _ random: inout SplitMix64) -> Item {
    var copy = item
    if random.chance(25) { copy.safeMode = nil }
    if random.chance(10) { copy.safeMode?.slideCount = random.pick([0, 3]) }
    if random.chance(10) { copy.libraryPath += "-2" }
    if random.chance(10) { copy.endPolicy = random.pick(EndOfDeckPolicy.allCases) }
    if random.chance(10) { copy.pdfNotes = copy.pdfNotes == nil ? .right : nil }
    if random.chance(5) { copy.kind = random.pick([.pdf, .images]) }
    return copy
}

/// No NaN: the walk compares events, and an event holding NaN does not equal itself.
private func randomShow(_ config: WalkConfig, _ random: inout SplitMix64) -> Show {
    var queue = decks.shuffled(using: &random).prefix(random.pick([0, 1, 2, 3, 4, 4, 4])).map { variant($0, &random) }
    if random.chance(8) { queue.append(random.pick(pool)) } // a repeated id, or the loop or situational queued
    var settings = ShowSettings(defaultEndPolicy: config.policy, endGuardSeconds: config.guardOn ? 3 : nil)
    if config.guardOn, random.chance(5) { settings.endGuardSeconds = random.pick([0, -1, .infinity]) }
    if random.chance(5) { settings.transitionTimeoutSeconds = random.pick([0, -1, .infinity]) }
    let loop = random.chance(85) ? variant(.L, &random) : nil
    let situational = random.chance(80) ? variant(.S, &random) : nil
    return Show(loop: loop, situational: situational, isSituationalArmed: random.chance(65), queue: queue,
                settings: settings)
}

private func randomCommand(_ random: inout SplitMix64) -> OperatorCommand {
    let id = random.chance(5) ? ItemID() : random.pick(pool).id
    return switch Int.random(in: 0..<13, using: &random) {
    case 0: .goLoop
    case 1: .goSituational
    case 2, 3, 4: .goNextInQueue
    case 5, 6: .goItem(id)
    case 7: .returnTo(id, slide: random.pick([-1, 0, 1, 4, 10, 99]))
    case 8, 9: .freeze
    case 10: .dismissResume
    default: .confirmEnd
    }
}

private func randomEvent(_ state: ShowState, _ stage: Stage, _ config: WalkConfig,
                         _ random: inout SplitMix64) -> ShowEvent {
    let slide = state.playback?.position.slide ?? 1
    // Without this most starts would be interrupted before they arrive.
    if case .transitioning(let transition) = state.content, random.chance(35) {
        return .player(transition.to.id, .started(Position(slide: slide, count: 10)))
    }
    switch Int.random(in: 0..<100, using: &random) {
    case ..<22: return .input(random.pick([.next, .next, .next, .previous, .black]))
    case ..<40: return .command(randomCommand(&random))
    case ..<68:
        let stale = PlaybackID(UInt64.random(in: 0...(state.lastToken + 1), using: &random))
        let id = random.chance(85) ? state.playback?.id ?? stale : stale
        let position = Position(slide: random.pick([slide, slide + 1, 4, 10]), count: 10, isAtEnd: random.chance(45))
        return .player(id, random.pick([
            .started(position), .positionChanged(position), .positionChanged(position), .positionChanged(position),
            .ended, .ended, .failed(reason: "boom"),
        ]))
    case ..<80:
        if let live = stage.timers.first, random.chance(75) { return .timerFired(live) }
        let never = TimerID.endGuard(state.lastToken + 1)
        return .timerFired(stage.timerHistory.isEmpty ? never : random.pick(stage.timerHistory))
    case ..<90: return .showEdited(random.chance(30) ? state.show : randomShow(config, &random))
    default:
        let other = random.pick(pool).id
        return .preloadFailed(random.chance(75) ? state.preload?.itemID ?? other : other, reason: "no codec")
    }
}

// MARK: - What a handler would hold, going by the effects alone

private func slot(_ item: Item) -> PreloadSlot {
    PreloadSlot(itemID: item.id, libraryPath: item.libraryPath, inputs: item.playerInputs(for: .primary))
}

private struct Violation: Error { let message: String }

private func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw Violation(message: message()) }
}

private struct Stage {
    var players: [PlaybackID] = [] // started and not stopped
    var loaded: PlayerInputs? // what the player started last was made from
    var timers: [TimerID] = [] // running
    var timerHistory: [TimerID] = []
    var preload: PreloadSlot?
    var curtain = false
    var cover: Cover
    var lastStarted: UInt64 = 0
    var startsInARow = 0 // since the last handled event from outside the failure ladder

    /// Applies one event, checks every invariant on the way and after it, and returns the step.
    mutating func apply(_ event: ShowEvent, to old: ShowState) throws -> ShowStep {
        if case .timerFired(let timer) = event { timers.removeAll { $0 == timer } }
        let step = ShowReducer.reduce(old, event)
        let new = step.state

        switch event {
        case .input, .command, .showEdited, .player(_, .started):
            if step.outcome == .handled { startsInARow = 0 }
        case .player, .timerFired, .preloadFailed: break
        }
        for effect in step.effects { try perform(effect, new) }
        if case .showEdited = event {
            let wasStarting = if case .transitioning = old.content { true } else { false }
            let quiet = step.effects.allSatisfy {
                switch $0 {
                case .preload, .cancelPreload, .persist, .log: true
                default: false
                }
            }
            try require(wasStarting || quiet, "an edit reached the stage: \(step.effects)")
            if !quiet { try requireRestart(from: old, step) }
        }

        try require(startsInARow <= 6, "\(startsInARow) starts without an outside event")
        try require(players == [new.playback?.id].compactMap { $0 }, "live players \(players), \(new.content)")
        var needed: [TimerID] = []
        switch new.content {
        case .empty: break
        case .transitioning(let transition):
            needed = [.transition(transition.to.id)]
            try require(curtain, "starting without the curtain")
            try require(transition.to.mode == .safeMode || !transition.to.isOutdated, "starting from an old version")
        case .showing(let playback):
            if let token = playback.endGuard {
                needed = [.endGuard(token)]
                try require(new.cover == .none, "an open guard under \(new.cover)")
                try require(playback.source == .item, "a guard on the \(playback.source)")
            }
            try require(curtain == playback.hasEnded, "curtain \(curtain), ended \(playback.hasEnded)")
            let wanted = new.preloadCandidate.map(slot)
            try require(new.preload == wanted, "the slot is not the candidate")
        }
        if let playback = new.playback {
            // Without assets there is nothing to compare: that start is about to fail.
            let differs = loaded != nil && loaded != playback.item.playerInputs(for: playback.mode)
            try require(playback.isOutdated == differs, "outdated \(playback.isOutdated), the player differs \(differs)")
        }
        if new.playback?.source == .item { try require(new.interruption == nil, "a deck is on, yet one is pending") }
        if new.interruption != old.interruption {
            try require(new.interruption == nil, "a pending deck appeared or changed")
            try require(event == .command(.dismissResume) || new.playback?.source == .item, "the pending deck was lost")
        }
        let queued = new.show.queue.map(\.id)
        if let anchor = new.queueAnchor { try require(queued.contains(anchor), "the anchor is not queued") }
        if let deck = new.playback, deck.source == .item, queued.contains(deck.item.id) {
            try require(new.queueAnchor == deck.item.id, "the anchor is not the deck on stage")
        }
        if case .transitioning(let was) = old.content, case .transitioning(let now) = new.content, was.to.id == now.to.id {
            try require(was.to.position.slide == now.to.position.slide, "the requested slide changed during the start")
        }
        try require(timers == needed, "running timers \(timers), needed \(needed)")
        try require(preload == new.preload, "preload held \(String(describing: preload)), slot differs")
        try require(cover == new.outputCover, "cover \(cover), state says \(new.outputCover)")

        let entry = LogEntry(event: event, from: old.phase, to: new.phase, outcome: step.outcome)
        let logs = step.effects.filter { if case .log = $0 { true } else { false } }
        try require(logs == [.log(entry)] && step.effects.last == .log(entry), "not exactly one, final, log")
        let persists = step.effects.filter { $0 == .persist }.count
        try require(persists == (new == old ? 0 : 1), "\(persists) persist, state changed: \(new != old)")
        if case .ignored = step.outcome {
            try require(new == old, "ignored, yet the state changed")
            let quiet = step.effects.allSatisfy {
                switch $0 {
                case .notify, .log: true
                default: false
                }
            }
            try require(quiet, "ignored, yet acted: \(step.effects)")
        }
        return step
    }

    /// An edit during a start does nothing, or starts the same item again at the same slide and nothing else.
    private func requireRestart(from old: ShowState, _ step: ShowStep) throws {
        guard case .transitioning(let was) = old.content, case .transitioning(let now) = step.state.content else {
            throw Violation(message: "an edit ended a start: \(step.effects)")
        }
        try require(was.to.mode == .primary && now.to.mode == .primary, "an edit restarted a safe-mode start")
        try require(was.to.item.playerInputs(for: .primary) != now.to.item.playerInputs(for: .primary),
                    "restarted without a change")
        let request = PlaybackRequest(id: now.to.id, item: now.to.item, mode: .primary, slide: was.to.position.slide,
                                      loops: was.to.source != .item)
        let seconds = step.state.show.settings.transitionTimeoutSeconds
        try require(now.to.item.id == was.to.item.id && Array(step.effects.dropLast()) == [
            .showCurtain(.asSeen), .cancelTimer(.transition(was.to.id)), .stop(was.to.id), .start(request),
            .startTimer(.transition(now.to.id), seconds: seconds), .persist,
        ], "not a plain restart: \(step.effects)")
    }

    private mutating func perform(_ effect: ShowEffect, _ new: ShowState) throws {
        switch effect {
        case .setCover(let above): cover = above
        case .showCurtain: curtain = true
        case .hideCurtain: curtain = false
        case .start(let request):
            try require(curtain, "start without the curtain")
            try require(players.isEmpty, "start \(request.id) while \(players) still runs")
            try require(request.id.rawValue > lastStarted, "id \(request.id) reused")
            let playback = new.playback
            try require(playback?.id == request.id && request.loops == (playback?.source != .item),
                        "start does not match the state: \(request.id)")
            try require(request.slide >= 1, "start at slide \(request.slide)")
            lastStarted = request.id.rawValue
            players.append(request.id)
            loaded = request.item.playerInputs(for: request.mode)
            if let held = preload, held.itemID == request.item.id {
                try require(held == slot(request.item), "start would use an outdated preload")
                preload = nil
            }
            startsInARow += 1
        case .send(let id, _): try require(players.contains(id), "send to \(id), which is not running")
        case .stop(let id):
            try require(players.contains(id), "stop of \(id), which is not running")
            try require(curtain || cover != .none, "stop of a visible player")
            players.removeAll { $0 == id }
        case .preload(let item):
            try require(preload == nil, "a second preload")
            preload = slot(item)
        case .cancelPreload(let id):
            try require(preload?.itemID == id, "cancel of a preload that is not held")
            preload = nil
        case .startTimer(let timer, let seconds):
            try require(!timerHistory.contains(timer), "timer \(timer) started twice")
            try require(seconds.isFinite && seconds > 0, "timer of \(seconds) s")
            timers.append(timer)
            timerHistory.append(timer)
        case .cancelTimer(let timer):
            try require(timerHistory.contains(timer), "cancel of \(timer), never started")
            timers.removeAll { $0 == timer }
        case .notify, .persist, .log: break
        }
    }
}

/// On copies: a player that always times out, or always fails, must reach the bottom of the ladder.
private func probeLadder(_ state: ShowState, _ stage: Stage) throws {
    var (current, held, timeouts) = (state, stage, 0)
    held.startsInARow = 1
    while case .transitioning(let transition) = current.content {
        try require(timeouts < 6, "still starting after 6 timeouts")
        current = try held.apply(.timerFired(.transition(transition.to.id)), to: current).state
        timeouts += 1
    }
    (current, held) = (state, stage)
    held.startsInARow = 1
    var failures = 0
    while let playback = current.playback, !playback.hasEnded {
        try require(failures < 6, "still playing after 6 failures")
        current = try held.apply(.player(playback.id, .failed(reason: "boom")), to: current).state
        failures += 1
    }
}

// MARK: - The walk

/// What a step went through, so that a walk which stops reaching something fails instead of passing quietly.
private func reached(_ event: ShowEvent, _ step: ShowStep, from old: ShowState) -> [String] {
    var tags = ["phase \(step.state.phase.rawValue)"]
    if step.state.playback?.mode == .safeMode { tags.append("safe mode") }
    if step.state.interruption != nil { tags.append("pending on \(step.state.phase.rawValue)") }
    if old.interruption != nil, step.state.playback?.source == .item { tags.append("pending ended by a deck") }
    if step.state.playback?.endGuard != nil { tags.append("guard open") }
    if step.state.content == .empty, step.state.lastToken > 0 { tags.append("emptied") }
    if case .showing(let playback) = step.state.content, playback.isOutdated { tags.append("outdated on stage") }
    if case .showEdited = event, step.effects.contains(where: { if case .start = $0 { true } else { false } }) {
        tags.append("restart by edit")
    }
    for effect in step.effects {
        switch effect {
        case .preload: tags.append("preload")
        case .cancelPreload: tags.append("cancelPreload")
        case .notify(.preloadFailed): tags.append("preload failed")
        default: break
        }
    }
    let handled = step.outcome == .handled
    switch event {
    case .input(let action): if handled { tags.append("input \(action.rawValue)") }
    case .command(.confirmEnd): if handled { tags.append("confirmEnd") }
    case .command(.dismissResume): if handled { tags.append("dismissResume") }
    case .command: break
    case .player: tags.append(handled ? "player event" : "stale or early player event")
    case .timerFired(.transition): tags.append(handled ? "start timeout" : "stale start timer")
    case .timerFired(.endGuard): tags.append(handled ? "guard timeout" : "stale guard timer")
    case .showEdited: tags.append("edit")
    case .preloadFailed: break
    }
    return tags
}

private let alwaysReached: Set<String> = [
    "phase loop", "phase situational", "phase presenting", "phase transitioning", "phase black", "phase frozen",
    "safe mode", "emptied", "preload", "cancelPreload", "preload failed", "input next", "input previous",
    "input black", "player event", "stale or early player event", "start timeout", "stale start timer", "edit",
    "outdated on stage", "restart by edit", "pending on loop", "pending on situational", "pending ended by a deck",
    "dismissResume",
]

@Test(arguments: configs)
func invariants(config: WalkConfig) {
    var seen = Set<String>()
    for seed in seeds {
        var random = SplitMix64(state: seed)
        var state = ShowState(show: randomShow(config, &random))
        if random.chance(50) { // as after a restart
            let point = ResumePoint(item: random.pick(decks), slide: 4)
            state.interruption = Interruption(point: point, savedAt: 0, wasStarting: random.chance(50))
        }
        var stage = Stage(cover: state.outputCover)
        for index in 0..<stepsPerWalk {
            let event = randomEvent(state, stage, config, &random)
            do {
                let step = try stage.apply(event, to: state)
                seen.formUnion(reached(event, step, from: state))
                state = step.state
                try probeLadder(state, stage)
            } catch {
                let message = (error as? Violation)?.message ?? "\(error)"
                Issue.record("\(config.testDescription), seed \(seed), step \(index): \(message)\nevent: \(event)")
                return
            }
        }
    }
    var expected = alwaysReached
    if config.guardOn { expected.formUnion(["guard open", "guard timeout", "stale guard timer", "confirmEnd"]) }
    #expect(expected.subtracting(seen) == [], "never reached by any walk")
}
