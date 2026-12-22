import Testing
@testable import PresenterCore

// Every test here reads `fullStep`; the other tests drop the preload effects.

// MARK: - Helpers

private func edited(_ change: (inout Show) -> Void) -> ShowEvent {
    var show = Show.fixture
    change(&show)
    return .showEdited(show)
}

private func queued(_ items: Item...) -> ShowEvent { edited { $0.queue = items } }

private let movedB: Item = {
    var item = Item.B
    item.libraryPath = "items/B2"
    return item
}()

private func slot(_ item: Item) -> PreloadSlot {
    PreloadSlot(itemID: item.id, libraryPath: item.libraryPath, inputs: item.playerInputs(for: .primary))
}

private extension ShowStep {
    var preloadEffects: [ShowEffect] {
        effects.filter {
            switch $0 {
            case .preload, .cancelPreload: true
            default: false
            }
        }
    }
}

/// Column N, then `item` on stage.
private func presenting(_ item: Item, in state: ShowState = Column.N.state) -> ShowState {
    state.after(.command(.goItem(item.id))).started()
}

private func started(_ number: UInt64, slide: Int = 1) -> ShowEvent {
    .player(PlaybackID(number), .started(Position(slide: slide, count: 10)))
}

private func moved(_ number: UInt64, to slide: Int, isAtEnd: Bool = false) -> ShowEvent {
    .player(PlaybackID(number), .positionChanged(Position(slide: slide, count: 10, isAtEnd: isAtEnd)))
}

private func failed(_ number: UInt64) -> ShowEvent { .player(PlaybackID(number), .failed(reason: "boom")) }

// MARK: - The candidate

/// A show with `change` applied, with `item` on stage.
private func onStage(_ item: Item, _ change: (inout Show) -> Void) -> ShowState {
    var show = Show.fixture
    change(&show)
    return presenting(item, in: ShowState(show: show))
}

@Test(arguments: [
    ("N", Column.N.state, nil),
    ("starting A", Column.T.state, nil),
    ("starting the loop", Column.TL.state, nil),
    ("loop showing", Column.L.state, Item.A),
    ("situational showing", Column.S.state, .A),
    ("loop showing, queue finished", presenting(.C).after(.command(.goLoop)).started(), nil),
    ("situational showing, queue finished", presenting(.C).after(.command(.goSituational)).started(), nil),
    ("loop showing, queue empty", onStage(.L) { $0.queue = [] }, nil),
    ("A", presenting(.A), .B),
    ("B", presenting(.B), .C),
    ("C, armed", presenting(.C), .S),
    ("C, disarmed", onStage(.C) { $0.isSituationalArmed = false }, .L),
    ("C, no situational", onStage(.C) { $0.situational = nil }, .L),
    ("C, armed, no loop", onStage(.C) { $0.loop = nil }, .S),
    ("C, disarmed, no loop", onStage(.C) { $0.loop = nil; $0.isSituationalArmed = false }, nil),
] as [(String, ShowState, Item?)])
func candidate(name: String, state: ShowState, expected: Item?) {
    #expect(state.preloadCandidate == expected, "\(name)")
}

// MARK: - The slot in every state

/// T and BT have just taken A out of the slot. TL still holds what was preloaded while A was on.
@Test(arguments: [
    (Column.N, nil), (.L, Item.A), (.S, .A), (.T, nil), (.TL, .B), (.P, .B), (.E, .B), (.G, .B), (.X, .B),
    (.BP, .B), (.BT, nil), (.FP, .B), (.FX, .B),
] as [(Column, Item?)])
func columnSlots(column: Column, item: Item?) {
    #expect(column.state.preload == item.map(slot))
}

/// The state table's "(pre B)" cells: `started` in T and BT.
@Test(arguments: [Column.T, .BT])
func preloadAfterStarted(column: Column) {
    let before = column.state
    let event = started(2, slide: 5)
    let step = before.fullStep(event)
    let log = LogEntry(event: event, from: before.phase, to: step.state.phase, outcome: .handled)
    #expect(step.effects == [.cancelTimer(.transition(PlaybackID(2))), .hideCurtain, .preload(.B), .persist, .log(log)])
    #expect(step.state.preload == slot(.B))
}

// MARK: - The slot over time

struct SlotCase: Sendable, CustomTestStringConvertible {
    let name: String
    let before: ShowState
    /// Each event with exactly the preload effects it emits and the slot it leaves.
    let steps: [(event: ShowEvent, effects: [ShowEffect], slot: Item?)]
    var testDescription: String { name }
}

private let slotCases = [
    SlotCase(name: "started emits one preload", before: Column.N.state.after(.command(.goLoop)), steps: [
        (started(1), [.preload(.A)], .A),
        (started(1), [], .A),
    ]),
    SlotCase(name: "position changes emit none", before: Column.P.state, steps: [
        (moved(2, to: 5), [], .B),
        (moved(2, to: 6), [], .B),
        (moved(2, to: 10, isAtEnd: true), [], .B),
    ]),
    SlotCase(name: "starting the preloaded item takes the slot", before: Column.L.state, steps: [
        (.command(.goNextInQueue), [], nil),
        (started(2), [.preload(.B)], .B),
    ]),
    SlotCase(name: "goItem on the preloaded item", before: Column.P.state, steps: [
        (.command(.goItem(Item.B.id)), [], nil),
        (started(3), [.preload(.C)], .C),
    ]),
    SlotCase(name: "the end of a deck starts the preloaded item", before: Column.E.state, steps: [
        (.input(.next), [], .B),
        (.input(.next), [], nil),
        (started(4), [.preload(.C)], .C),
    ]),
    SlotCase(name: "elsewhere, still next", before: Column.P.state, steps: [
        (.command(.goLoop), [], .B),
        (started(3), [], .B),
    ]),
    SlotCase(name: "elsewhere, no longer next", before: Column.P.state, steps: [
        (.command(.goItem(Item.C.id)), [], .B),
        (moved(3, to: 1), [], .B),
        (started(3), [.cancelPreload(Item.B.id), .preload(.S)], .S),
        (moved(3, to: 2), [], .S),
    ]),
    SlotCase(name: "reorder", before: Column.P.state, steps: [
        (queued(.A, .C, .B), [.cancelPreload(Item.B.id), .preload(.C)], .C),
        (queued(.A, .C, .B), [], .C),
    ]),
    SlotCase(name: "preloaded item removed", before: Column.P.state, steps: [
        (queued(.A, .C), [.cancelPreload(Item.B.id), .preload(.C)], .C),
        (moved(2, to: 5), [], .C),
    ]),
    SlotCase(name: "item on stage removed", before: presenting(.B), steps: [
        // The anchor steps back to A, and C is still the one after it.
        (queued(.A, .C), [], .C),
    ]),
    SlotCase(name: "queue emptied during a deck", before: Column.P.state, steps: [
        (queued(), [.cancelPreload(Item.B.id), .preload(.S)], .S),
        (queued(), [], .S),
    ]),
    SlotCase(name: "queue emptied during the loop", before: Column.L.state, steps: [
        (queued(), [.cancelPreload(Item.A.id)], nil),
        (queued(), [], nil),
        (.input(.black), [], nil),
    ]),
    SlotCase(name: "changed libraryPath", before: Column.P.state, steps: [
        (queued(.A, movedB, .C), [.cancelPreload(Item.B.id), .preload(movedB)], movedB),
        (queued(.A, movedB, .C), [], movedB),
    ]),
    SlotCase(name: "item on stage removed and put back", before: presenting(.B), steps: [
        (queued(.A, .C), [], .C),
        (queued(.A, .B, .C), [], .C),
    ]),
    SlotCase(name: "changed libraryPath during another start", before: Column.TL.state, steps: [
        (queued(.A, movedB, .C), [], .B),
        (.command(.goNextInQueue), [.cancelPreload(Item.B.id)], nil),
        (started(4), [.preload(.C)], .C),
    ]),
    SlotCase(name: "disarming swaps S for L", before: presenting(.C), steps: [
        (edited { $0.isSituationalArmed = false }, [.cancelPreload(Item.S.id), .preload(.L)], .L),
        (edited { $0.isSituationalArmed = true }, [.cancelPreload(Item.L.id), .preload(.S)], .S),
    ]),
    SlotCase(name: "no fallback left", before: presenting(.C), steps: [
        (edited { $0.loop = nil; $0.isSituationalArmed = false }, [.cancelPreload(Item.S.id)], nil),
    ]),
    SlotCase(name: "nothing new while a start is in progress", before: Column.T.state, steps: [
        (queued(.A, .C, .B), [], nil),
        (started(2), [.preload(.C)], .C),
    ]),
    SlotCase(name: "nothing cancelled while a start is in progress", before: Column.TL.state, steps: [
        (queued(.A, .C), [], .B),
        (started(3), [.cancelPreload(Item.B.id), .preload(.C)], .C),
    ]),
    SlotCase(name: "the ladder takes the preloaded fallback", before: presenting(.C), steps: [
        (failed(1), [], .S),
        (failed(2), [], nil),
        (started(3), [], nil),
    ]),
    SlotCase(name: "an empty stage keeps the slot", before: Column.L.state, steps: [
        (failed(1), [], .A),
        (failed(2), [], .A),
    ]),
]

@Test(arguments: slotCases)
func slot(testCase: SlotCase) {
    var state = testCase.before
    for (index, expected) in testCase.steps.enumerated() {
        let step = state.fullStep(expected.event)
        state = step.state
        #expect(step.preloadEffects == expected.effects, "step \(index)")
        #expect(state.preload == expected.slot.map(slot), "step \(index)")
    }
}

// MARK: - An edit of the item that waits

struct WaitingCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let before: ShowState
    let edited: Item
    /// Whose player waits afterwards.
    let slot: Item
    /// Dropped and prepared again from `slot`; otherwise nothing is asked of any player.
    let reloads: Bool

    init(_ name: String, _ before: ShowState, _ edited: Item, slot: Item, reloads: Bool) {
        testDescription = name; self.before = before; self.edited = edited; self.slot = slot; self.reloads = reloads
    }
}

private extension ShowState {
    func replacing(_ item: Item) -> ShowState { after(.showEdited(show.replacing(item))) }
}

private let waitingCases = [
    WaitingCase("moved", Column.L.state, .A.moved, slot: .A.moved, reloads: true),
    WaitingCase("cosmetic", Column.L.state, .A.cosmetic, slot: .A, reloads: false),
    WaitingCase("new safe-mode assets", Column.L.state, .A.newSafe, slot: .A, reloads: false),
    WaitingCase("another item moved", Column.L.state, .B.moved, slot: .A, reloads: false),
    WaitingCase("notes marked", presenting(.B), .C.noted, slot: .C.noted, reloads: true),
    WaitingCase("the new safe-mode assets after notes were marked", presenting(.B).replacing(.C.noted), .C.noted.newSafe,
                slot: .C.noted, reloads: false),
    WaitingCase("another kind", presenting(.B), .C.of(.images), slot: .C.of(.images), reloads: true),
    WaitingCase("situational moved", presenting(.C), .S.moved, slot: .S.moved, reloads: true),
    WaitingCase("loop moved", onStage(.C) { $0.isSituationalArmed = false }, .L.moved, slot: .L.moved, reloads: true),
    WaitingCase("moved, under black", Column.BP.state, .B.moved, slot: .B.moved, reloads: true),
    WaitingCase("moved, stage empty", Column.L.state.failed().failed(), .A.moved, slot: .A, reloads: false),
    WaitingCase("another kind, during another start", Column.TL.state, .B.of(.pdf), slot: .B, reloads: false),
    WaitingCase("moved after a failed preload", Column.P.state.after(preloadFailed(.B)), .B.moved, slot: .B.moved,
                reloads: true),
]

@Test(arguments: waitingCases)
func waitingPlayerFollowsItsItem(testCase: WaitingCase) {
    let before = testCase.before
    let event = ShowEvent.showEdited(before.show.replacing(testCase.edited))
    let step = before.fullStep(event)
    let reload: [ShowEffect] = testCase.reloads ? [.cancelPreload(testCase.slot.id), .preload(testCase.slot)] : []
    let log = LogEntry(event: event, from: before.phase, to: before.phase, outcome: .handled)
    #expect(step.effects == reload + [.persist, .log(log)])
    #expect(step.state.preload == slot(testCase.slot))
}

/// `start` takes the preloaded player, so an outdated one has to be gone before it.
@Test(arguments: [
    ("moved, during another start", Column.TL.state, movedB, OperatorCommand.goNextInQueue, 4),
    ("another kind, during another start", Column.TL.state, .B.of(.pdf), .goNextInQueue, 4),
    ("moved, stage empty", Column.L.state.failed().failed(), .A.moved, .goItem(Item.A.id), 3),
] as [(String, ShowState, Item, OperatorCommand, UInt64)])
func outdatedPreloadCancelledBeforeTheStart(name: String, before: ShowState, edited: Item, command: OperatorCommand,
                                            id: UInt64) throws {
    let step = before.replacing(edited).fullStep(.command(command))
    let request = PlaybackRequest(id: PlaybackID(id), item: edited, mode: .primary, slide: 1, loops: false)
    #expect(step.preloadEffects == [.cancelPreload(edited.id)], "\(name)")
    #expect(step.state.preload == nil, "\(name)")
    let cancel = try #require(step.effects.firstIndex(of: .cancelPreload(edited.id)))
    let start = try #require(step.effects.firstIndex(of: .start(request)))
    #expect(cancel < start)
}

/// What the player side would hold, going by the effects alone: never more than one preload, and it is the slot's.
@Test func oneAtATime() {
    var state = Column.N.state
    var held: [ItemID] = []
    let commands: [OperatorCommand] = [
        .goLoop, .goNextInQueue, .goNextInQueue, .goItem(Item.A.id), .goSituational, .goItem(Item.C.id), .goLoop,
    ]
    var events: [(ShowState) -> ShowEvent] = []
    for command in commands {
        events.append { _ in .command(command) }
        events.append { .player($0.currentID, .started(Position(slide: 1, count: 10))) }
    }
    for show in [Show(loop: .L, queue: [.C, .B, .A]), Show(queue: [.B, .A]), .fixture, Show(), .fixture] {
        events.append { _ in .showEdited(show) }
        events.append { _ in .command(.goNextInQueue) }
        events.append { .player($0.currentID, .started(Position(slide: 1, count: 10))) }
    }

    for (index, make) in events.enumerated() {
        let step = state.fullStep(make(state))
        state = step.state
        for effect in step.effects {
            switch effect {
            case .preload(let item):
                #expect(held.isEmpty, "event \(index)")
                held.append(item.id)
            case .cancelPreload(let id):
                #expect(held == [id], "event \(index)")
                held.removeAll { $0 == id }
            case .start(let request): held.removeAll { $0 == request.item.id }
            default: break
            }
        }
        #expect(held == [state.preload?.itemID].compactMap { $0 }, "event \(index)")
    }
}

// MARK: - A failed preload

private func preloadFailed(_ item: Item) -> ShowEvent { .preloadFailed(item.id, reason: "no codec") }

@Test(arguments: [
    ("the slot", Column.P.state, Item.B, true),
    ("the slot, under black", Column.BP.state, .B, true),
    ("the slot, while another item starts", Column.TL.state, .B, true),
    ("another item", Column.P.state, .C, false),
    ("the item on stage", Column.P.state, .A, false),
    ("nothing preloaded", Column.N.state, .A, false),
    ("already taken by its start", Column.T.state, .A, false),
])
func failure(name: String, before: ShowState, item: Item, current: Bool) {
    let event = preloadFailed(item)
    let step = before.fullStep(event)
    let outcome = current ? Outcome.handled : .ignored(.stale)
    let log = ShowEffect.log(LogEntry(event: event, from: before.phase, to: before.phase, outcome: outcome))
    let notice = ShowEffect.notify(.preloadFailed(item.id, reason: "no codec"))
    #expect(step.state == before, "\(name)")
    #expect(step.effects == (current ? [notice, log] : [log]), "\(name)")
    #expect(step.outcome == outcome, "\(name)")
}

@Test func failedPreloadIsNotRetried() {
    var state = Column.P.state.after(preloadFailed(.B))
    let later: [ShowEvent] = [
        moved(2, to: 5), .input(.next), .input(.black), .input(.black), .showEdited(.fixture),
        .command(.goLoop), started(3), .timerFired(.transition(PlaybackID(3))),
    ]
    for event in later {
        let step = state.fullStep(event)
        state = step.state
        #expect(step.preloadEffects == [], "\(event)")
        #expect(!step.effects.contains { if case .notify = $0 { true } else { false } }, "\(event)")
        #expect(state.preload == slot(.B), "\(event)")
    }

    // The real start still tries, then degrades.
    let start = state.fullStep(.command(.goNextInQueue))
    let request = PlaybackRequest(id: PlaybackID(4), item: .B, mode: .primary, slide: 1, loops: false)
    #expect(start.effects.contains(.start(request)))
    #expect(start.preloadEffects == [])
    #expect(start.state.preload == nil)
    #expect(start.state.failed().playback?.mode == .safeMode)
}
