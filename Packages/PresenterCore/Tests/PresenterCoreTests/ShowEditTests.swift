import Testing
@testable import PresenterCore

// The state table's `showEdited` row is in TransitionTests.swift.

// MARK: - Helpers

private let D = Item(title: "D", kind: .pdf, source: SourceFile(originalPath: "/decks/D"), libraryPath: "items/D")

private extension Show {
    func changed(_ change: (inout Show) -> Void) -> Show {
        var copy = self
        change(&copy)
        return copy
    }

    func queued(_ items: Item...) -> Show { changed { $0.queue = items } }
}

private extension ShowState {
    /// Sends the edit and checks that the audience is not touched: nothing but `persist` (when the state
    /// changed) and the log, the same cover, the same phase, and the same start still on stage.
    func edited(_ show: Show, _ name: String = "", sourceLocation: SourceLocation = #_sourceLocation) -> ShowState {
        let event = ShowEvent.showEdited(show)
        let step = step(event)
        let log = ShowEffect.log(LogEntry(event: event, from: phase, to: phase, outcome: .handled))
        #expect(step.effects == (step.state == self ? [log] : [.persist, log]), "\(name)", sourceLocation: sourceLocation)
        #expect(step.outcome == .handled, "\(name)", sourceLocation: sourceLocation)
        #expect(step.state.show == show.normalized(), "\(name)", sourceLocation: sourceLocation)
        #expect(step.state.cover == cover, "\(name)", sourceLocation: sourceLocation)
        #expect(step.state.phase == phase, "\(name)", sourceLocation: sourceLocation)
        #expect(step.state.lastPresented == lastPresented, "\(name)", sourceLocation: sourceLocation)
        #expect(step.state.lastToken == lastToken, "\(name)", sourceLocation: sourceLocation)
        var onStage = playback
        onStage?.item = step.state.playback?.item ?? D
        #expect(step.state.playback == onStage, "\(name)", sourceLocation: sourceLocation)
        #expect(step.state.playback?.item.id == playback?.item.id, "\(name)", sourceLocation: sourceLocation)
        return step.state
    }

    /// `goNextInQueue` starts `item`; with nil the queue is finished.
    func expectNext(_ item: Item?, _ name: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let step = step(.command(.goNextInQueue))
        if let item {
            #expect(step.state.playback?.item == item, "\(name)", sourceLocation: sourceLocation)
            #expect(step.state.queueAnchor == item.id, "\(name)", sourceLocation: sourceLocation)
        } else {
            #expect(step.effects.first == .notify(.queueFinished), "\(name)", sourceLocation: sourceLocation)
        }
    }
}

/// `item` on stage at slide 4.
private func presenting(_ item: Item) -> ShowState {
    Column.N.state.after(.command(.goItem(item.id))).started().positionChanged(4)
}

// MARK: - Other items

@Test(arguments: [
    ("add after the current", [Item.A, D, .B, .C], D),
    ("add before the current", [D, .A, .B, .C], .B),
    ("reorder the others", [.A, .C, .B], .C),
    ("move the current between the others", [.B, .A, .C], .C),
    ("move the current to the end", [.B, .C, .A], nil),
    ("remove another", [.A, .C], .C),
    ("remove all others", [.A], nil),
] as [(String, [Item], Item?)])
func otherItemsEdited(name: String, queue: [Item], next: Item?) {
    let before = Column.P.state
    let after = before.edited(before.show.changed { $0.queue = queue }, name)
    #expect(after.content == before.content, "\(name)")
    #expect(after.queueAnchor == Item.A.id, "\(name)")
    after.expectNext(next, name)
}

// MARK: - The current item removed

@Test(arguments: [
    ("first", Item.A, nil, Item.B),
    ("middle", .B, Item.A.id, .C),
    ("last", .C, Item.B.id, nil),
] as [(String, Item, ItemID?, Item?)])
func currentItemRemoved(name: String, current: Item, anchor: ItemID?, next: Item?) {
    let before = presenting(current)
    let after = before.edited(before.show.changed { $0.queue.removeAll { $0.id == current.id } }, name)
    // It keeps playing from its own copy, and can still be moved and recovered.
    #expect(after.content == before.content, "\(name)")
    #expect(after.queueAnchor == anchor, "\(name)")
    #expect(after.step(.input(.next)).effects.first == .send(before.currentID, .next), "\(name)")
    let recovered = after.failed()
    #expect(recovered.playback?.item == current, "\(name)")
    #expect(recovered.playback?.mode == .safeMode, "\(name)")
    #expect(recovered.playback?.position.slide == 4, "\(name)")
    #expect(recovered.queueAnchor == anchor, "\(name)")
    after.expectNext(next, name)
    // The end of the deck goes on to the same item.
    let left = after.positionChanged(10, isAtEnd: true).after(.input(.next)).after(.input(.next))
    #expect(left.playback?.item == next ?? .S, "\(name)")
}

@Test func startingItemRemoved() {
    let before = Column.T.state
    let after = before.edited(before.show.queued(.B, .C))
    #expect(after.content == before.content)
    #expect(after.queueAnchor == nil)
    #expect(after.started().playback?.item == .A)
    #expect(after.failed().playback?.item == .A)
    #expect(after.failed().playback?.mode == .safeMode)
}

// MARK: - The anchor

@Test(arguments: [
    ("the anchor", [Item.A, .B], Item.B.id, nil),
    ("the anchor and the one before", [.A], Item.A.id, nil),
    ("the anchor and everything before", [D], nil, D),
    ("the whole queue", [], nil, nil),
    ("the anchor, earlier ones reordered", [.B, .A, D], Item.B.id, Item.A),
    ("the anchor, with an item added in its place", [.A, .B, D], Item.B.id, D),
    ("an item before the anchor", [.B, .C], Item.C.id, nil),
] as [(String, [Item], ItemID?, Item?)])
func anchorEdited(name: String, queue: [Item], anchor: ItemID?, next: Item?) {
    // C has been presented and the loop is on, so only the anchor remembers where the queue was.
    let before = presenting(.C).after(.command(.goLoop)).started()
    let after = before.edited(before.show.changed { $0.queue = queue }, name)
    #expect(after.content == before.content, "\(name)")
    #expect(after.queueAnchor == anchor, "\(name)")
    after.expectNext(next, name)
}

/// B removed and put back, by mistake or as a reorder: B is still the one the queue goes on from.
@Test(arguments: [("on stage", true), ("starting", false)])
func currentItemRemovedAndPutBack(name: String, isShowing: Bool) {
    let before = isShowing ? presenting(.B) : Column.P.state.after(.command(.goNextInQueue))
    let after = before.edited(before.show.queued(.A, .C), name).edited(before.show, name)
    #expect(after == before, "\(name)")
    let showing = isShowing ? after : after.started()
    showing.expectNext(.C, name)
    let left = showing.positionChanged(10, isAtEnd: true).after(.input(.next)).after(.input(.next))
    #expect(left.playback?.item == .C, "\(name)")
}

/// The anchor kept for a cancelled start steps back like the anchor itself.
@Test func anchorRemovedDuringAStartThatIsCancelled() {
    let before = presenting(.B).after(.command(.goNextInQueue))
    let after = before.edited(before.show.queued(.A, .C))
    #expect(after.queueAnchor == Item.C.id)
    let cancelled = after.after(.command(.goLoop))
    #expect(cancelled.queueAnchor == Item.A.id)
    cancelled.expectNext(.C, "cancelled")
}

// MARK: - The item on stage

private func refreshed(_ item: Item) -> Item {
    var copy = item
    copy.title = "renamed"
    copy.endPolicy = .black
    copy.libraryPath = "items/renamed"
    copy.safeMode = SafeModeAssets(directory: "items/renamed/safe", slideCount: 12)
    return copy
}

@Test(arguments: [
    (Column.L, Item.L), (.S, .S), (.P, .A), (.G, .A), (.X, .A), (.BP, .A), (.FP, .A),
])
func stageItemRefreshed(column: Column, item: Item) {
    let before = column.state
    let after = before.edited(before.show.replacing(refreshed(item)))
    #expect(after.playback?.item == refreshed(item))
    #expect(after.playback?.isOutdated == true)
    #expect(after.queueAnchor == before.queueAnchor)
    // In X the deck has ended, where a failure is ignored; either way the copy on stage is the edited one.
    #expect(after.failed().playback?.item == refreshed(item))
}

/// The policy that applies at the end is the edited one.
@Test(arguments: [("on stage", Column.E.state), ("starting", Column.T.state)])
func editedPolicyApplies(name: String, before: ShowState) {
    var deck = Item.A
    deck.endPolicy = .black
    var after = before.edited(before.show.replacing(deck), name)
    if case .transitioning = after.content { after = after.started().positionChanged(10, isAtEnd: true) }
    let left = after.after(.input(.next)).after(.input(.next))
    #expect(left.outputCover == .black, "\(name)")
    #expect(left.playback?.item == deck, "\(name)")
}

/// An edit does not close an open guard. With `hold`, Next is ignored until the timer or `confirmEnd`.
@Test(arguments: [("confirmEnd", ShowEvent.command(.confirmEnd)), ("timer", .timerFired(.endGuard(3)))])
func policyEditedToHoldWithGuardOpen(name: String, close: ShowEvent) {
    let before = Column.G.state
    let after = before.edited(before.show.changed { $0.settings.defaultEndPolicy = .hold }, name)
    #expect(after.content == before.content, "\(name)")

    let ignored = after.step(.input(.next))
    #expect(ignored.outcome == .ignored(.heldAtEnd), "\(name)")
    #expect(ignored.state == after, "\(name)")

    let closed = after.step(close)
    #expect(closed.state.playback?.id == before.currentID, "\(name)")
    #expect(closed.state.playback?.endGuard == nil, "\(name)")
    #expect(closed.state.playback?.item == .A, "\(name)")
    #expect(closed.outcome == .handled, "\(name)")
}

// MARK: - The player on stage or starting is made from something the item no longer is

private extension ShowState {
    /// Several edits of one item, one after the other.
    func editing(_ items: Item...) -> ShowState {
        items.reduce(self) { $0.after(.showEdited($0.show.replacing($1))) }
    }

    func removing(_ item: Item) -> ShowState {
        after(.showEdited(show.changed { $0.queue.removeAll { $0.id == item.id } }))
    }
}

/// `item` starting at `slide` instead of the current player, whose `teardown` comes after the curtain.
private func starts(_ id: UInt64, _ item: Item, _ mode: PlaybackMode = .primary, slide: Int = 1, loops: Bool = false,
                    teardown: ShowEffect...) -> [ShowEffect] {
    let request = PlaybackRequest(id: PlaybackID(id), item: item, mode: mode, slide: slide, loops: loops)
    return [.showCurtain(.asSeen)] + teardown + [.start(request), .startTimer(.transition(PlaybackID(id)), seconds: 10)]
}

private let safeStart = Column.T.state.failed() // A starting in safe mode, id 3
private let returning = Column.L.state.after(.command(.returnTo(Item.A.id, slide: 7)))

/// The player is left alone: the whole effect list is `persist` and the log.
@Test(arguments: [
    ("on stage", Column.P.state, Item.A.moved, true),
    ("on stage, another kind", Column.P.state, .A.of(.pdf), true),
    ("on stage, twice", Column.P.state.editing(.A.moved), .A.moved.moved, true),
    ("on stage, reverted", Column.P.state.editing(.A.moved), .A, false),
    ("on stage, twice, then reverted", Column.P.state.editing(.A.moved, .A.moved.moved), .A, false),
    ("on stage, nothing a player reads", Column.P.state, .A.cosmetic, false),
    ("on stage, safe assets", Column.P.state, .A.newSafe, false),
    ("on stage, removed and put back", Column.P.state.editing(.A.moved).removing(.A), .A, false),
    ("on stage, removed and put back changed", Column.P.state.removing(.A), .A.moved, true),
    ("notes marked on stage", presenting(.C), .C.noted, true),
    ("under black", Column.BP.state, .A.moved, true),
    ("under black, reverted", Column.BP.state.editing(.A.moved), .A, false),
    ("under freeze", Column.FP.state, .A.moved, true),
    ("under freeze, reverted", Column.FP.state.editing(.A.moved), .A, false),
    ("guard open", Column.G.state, .A.moved, true),
    ("ended", Column.X.state, .A.moved, true),
    ("ended, under freeze", Column.FX.state, .A.moved, true),
    ("loop", Column.L.state, .L.moved, true),
    ("loop, reverted", Column.L.state.editing(.L.moved), .L, false),
    ("situational", Column.S.state, .S.moved, true),
    ("safe mode, other assets", safeStart.started(), .A.newSafe, true),
    ("safe mode, no assets", safeStart.started(), .A.noSafe, true),
    ("safe mode, assets back", safeStart.started().editing(.A.noSafe), .A, false),
    ("safe mode, another file", safeStart.started(), .A.moved, false),
    ("starting, nothing a player reads", Column.T.state, .A.cosmetic, false),
    ("starting, safe assets", Column.T.state, .A.newSafe, false),
    ("starting in safe mode, other assets", safeStart, .A.newSafe, true),
    ("starting in safe mode, no assets", safeStart, .A.noSafe, true),
    ("starting in safe mode, another file", safeStart, .A.moved, false),
] as [(String, ShowState, Item, Bool)])
func editLeavesThePlayerAlone(name: String, before: ShowState, item: Item, isOutdated: Bool) {
    // A removed item comes back at the front of the queue.
    let isKnown = before.show.queue.contains { $0.id == item.id } || [Item.L.id, Item.S.id].contains(item.id)
    let show = isKnown ? before.show.replacing(item) : before.show.changed { $0.queue.insert(item, at: 0) }
    let after = before.edited(show, name)
    let log = LogEntry(event: .showEdited(show), from: before.phase, to: before.phase, outcome: .handled)
    #expect(before.fullStep(.showEdited(show)).effects == [.persist, .log(log)], "\(name)")
    #expect(after.playback?.item == item, "\(name)")
    #expect(after.playback?.isOutdated == isOutdated, "\(name)")
}

/// It keeps its copy. Taking it out of the show neither marks it nor clears the mark.
@Test(arguments: [
    ("on stage", Column.P.state, false), ("starting", Column.T.state, false),
    ("on stage, outdated", Column.P.state.editing(.A.moved), true),
])
func removedItemKeepsItsMark(name: String, before: ShowState, isOutdated: Bool) {
    let after = before.edited(before.show.queued(.B, .C), name)
    #expect(after.playback == before.playback, "\(name)")
    #expect(after.playback?.isOutdated == isOutdated, "\(name)")
}

/// Nobody has seen the starting player: it is replaced behind the same curtain, once.
@Test(arguments: [
    ("a deck", Column.T.state, Item.A.moved, 2, 3, 1),
    ("under black", Column.BT.state, .A.moved, 2, 3, 1),
    ("under freeze", Column.T.state.after(.command(.freeze)), .A.moved, 2, 3, 1),
    ("the loop", Column.TL.state, .L.moved, 3, 4, 1),
    ("the situational item", Column.L.state.after(.command(.goSituational)), .S.moved, 2, 3, 1),
    ("a slide asked for", returning, .A.moved, 2, 3, 7),
    ("a slide asked for, after a report", returning.positionChanged(1), .A.moved, 2, 3, 7),
    ("notes marked", Column.L.state.after(.command(.goItem(Item.C.id))), .C.noted, 2, 3, 1),
    ("twice", Column.T.state.editing(.A.moved), .A.moved.moved, 3, 4, 1),
    ("reverted", Column.T.state.editing(.A.moved), .A, 3, 4, 1),
] as [(String, ShowState, Item, UInt64, UInt64, Int)])
func editRestartsAnUnseenStart(name: String, before: ShowState, item: Item, old: UInt64, new: UInt64, slide: Int) {
    guard case .transitioning(let transition) = before.content else {
        Issue.record("\(name): not starting")
        return
    }
    let show = before.show.replacing(item)
    let step = before.fullStep(.showEdited(show))
    let source = transition.to.source
    let playback = Playback(id: PlaybackID(new), source: source, item: item, mode: .primary,
                            position: Position(slide: slide), loaded: item.playerInputs(for: .primary))
    var expected = before // the cover, the anchor and the deck presented last stay
    expected.show = show
    expected.content = .transitioning(Transition(from: before.phase, to: playback, anchorBefore: transition.anchorBefore))
    expected.lastToken = new
    #expect(step.state == expected, "\(name)")
    let log = LogEntry(event: .showEdited(show), from: before.phase, to: before.phase, outcome: .handled)
    let restart = starts(new, item, slide: slide, loops: source != .item,
                         teardown: .cancelTimer(.transition(PlaybackID(old))), .stop(PlaybackID(old)))
    #expect(step.effects == restart + [.persist, .log(log)], "\(name)")
    #expect(step.state.playback?.isOutdated == false, "\(name)")

    // The same edit again is no change, so there is no second restart.
    let again = step.state.fullStep(.showEdited(show))
    #expect(again.state == step.state, "\(name)")
    #expect(again.effects == [.log(log)], "\(name)")

    // The abandoned player and its timer are told apart by their id.
    let late: [ShowEvent] = [
        .player(PlaybackID(old), .started(Position(slide: 1))), .player(PlaybackID(old), .positionChanged(Position(slide: 2))),
        .player(PlaybackID(old), .ended), .player(PlaybackID(old), .failed(reason: "late")),
        .timerFired(.transition(PlaybackID(old))),
    ]
    for event in late {
        let ignored = step.state.fullStep(event)
        #expect(ignored.state == step.state, "\(name), \(event)")
        #expect(ignored.outcome == .ignored(.stale), "\(name), \(event)")
        #expect(ignored.effects.count == 1, "\(name), \(event)") // the log
    }
}

/// Removed during its start and put back changed: only the stored inputs can tell.
@Test func startingItemPutBackChanged() {
    let after = Column.T.state.removing(.A).after(.showEdited(Show.fixture.replacing(.A.moved)))
    #expect(after == Column.T.state.editing(.A.moved).after(.showEdited(Show.fixture.replacing(.A.moved))))
    #expect(after.currentID == PlaybackID(3))
}

@Test func restartedStartStillCountsAsUnseen() {
    let restarted = Column.T.state.editing(.A.moved)
    #expect(restarted.queueAnchor == Item.A.id)
    let cancelled = restarted.after(.command(.goLoop))
    #expect(cancelled.queueAnchor == nil)
    cancelled.expectNext(.A.moved, "cancelled")
}

private let loopLeft = Column.L.state.editing(.L.moved).after(.command(.goSituational)).started()
private let deckLeft = Column.P.state.editing(.A.moved).after(.command(.goLoop)).started()
private let stop2 = ShowEffect.stop(PlaybackID(2))
private let boom = PlayerEvent.failed(reason: "boom")

/// Every way the new version gets on stage, and a restarted start that fails.
@Test(arguments: [
    ("the loop, left and back", loopLeft, ShowEvent.command(.goLoop), starts(3, .L.moved, loops: true, teardown: stop2)),
    ("a deck, left and back", deckLeft, .command(.returnTo(Item.A.id, slide: 4)),
     starts(4, .A.moved, slide: 4, teardown: .stop(PlaybackID(3)))),
    ("previous on an ended deck", Column.X.state.editing(.A.moved), .input(.previous),
     starts(4, .A.moved, slide: 10, teardown: stop2)),
    ("safe mode after a failure", Column.P.state.editing(.A.moved.newSafe), .player(PlaybackID(2), boom),
     [.notify(.playbackFailed(Item.A.id, .primary, reason: "boom"))]
         + starts(3, .A.moved.newSafe, .safeMode, slide: 4, teardown: stop2)),
    ("no safe mode left after a failure", Column.P.state.editing(.A.moved.noSafe), .player(PlaybackID(2), boom),
     [.notify(.playbackFailed(Item.A.id, .primary, reason: "boom"))] + starts(3, .S, loops: true, teardown: stop2)),
    ("a restarted start fails", returning.editing(.A.moved), .player(PlaybackID(3), boom),
     [.notify(.playbackFailed(Item.A.id, .primary, reason: "boom"))]
         + starts(4, .A.moved, .safeMode, slide: 7,
                  teardown: .cancelTimer(.transition(PlaybackID(3))), .stop(PlaybackID(3)))),
] as [(String, ShowState, ShowEvent, [ShowEffect])])
func nextStartUsesTheNewVersion(name: String, before: ShowState, event: ShowEvent, effects: [ShowEffect]) {
    let step = before.fullStep(event)
    let log = LogEntry(event: event, from: before.phase, to: .transitioning, outcome: .handled)
    #expect(step.effects == effects + [.persist, .log(log)], "\(name)")
    #expect(step.state.playback?.isOutdated == false, "\(name)")
    #expect(step.state.started().playback?.isOutdated == false, "\(name)")
}

/// Asking for the item that is already on stage does not reload it.
@Test(arguments: [
    ("loop", Column.L.state.editing(.L.moved), OperatorCommand.goLoop),
    ("deck", Column.P.state.editing(.A.moved), .goItem(Item.A.id)),
])
func outdatedItemIsAlreadyThere(name: String, before: ShowState, command: OperatorCommand) {
    let step = before.fullStep(.command(command))
    let log = LogEntry(event: .command(command), from: before.phase, to: before.phase, outcome: .ignored(.alreadyThere))
    #expect(step.state == before, "\(name)")
    #expect(step.effects == [.log(log)], "\(name)")
}

// MARK: - Loop and situational while showing

@Test(arguments: [
    ("disarmed", Show.fixture.changed { $0.isSituationalArmed = false }, ItemID?.some(Item.S.id)),
    ("removed", Show.fixture.changed { $0.situational = nil }, nil),
    ("replaced", Show.fixture.changed { $0.situational = D }, D.id),
])
func situationalEditedWhileShowing(name: String, show: Show, goes: ItemID?) {
    let before = Column.S.state
    let after = before.edited(show, name)
    #expect(after.content == before.content, "\(name)")
    // The button now means the edited show.
    let step = after.step(.command(.goSituational))
    switch goes {
    case Item.S.id: #expect(step.outcome == .ignored(.alreadyThere), "\(name)")
    case let id?: #expect(step.state.playback?.item.id == id, "\(name)")
    case nil: #expect(step.effects.first == .notify(.noSituational), "\(name)")
    }
    #expect(after.failed().playback?.item == .S, "\(name)")
}

@Test func loopReplacedWhileShowing() {
    let before = Column.L.state
    let after = before.edited(before.show.changed { $0.loop = D })
    #expect(after.content == before.content)
    let step = after.step(.command(.goLoop))
    #expect(step.state.playback?.item == D)
    #expect(step.state.playback?.source == .loop)
}

@Test func loopRemovedWhileShowing() {
    let before = Column.L.state
    let after = before.edited(before.show.changed { $0.loop = nil })
    #expect(after.content == before.content)
    #expect(after.step(.command(.goLoop)).effects.first == .notify(.noLoop))
    #expect(after.failed().playback?.item == .L)
    #expect(after.failed().playback?.mode == .safeMode)
    #expect(after.failed().failed().content == .empty)
}

// MARK: - Return to a removed deck

@Test func returnToRemovedLastDeck() {
    let before = presenting(.B).after(.command(.goLoop)).started()
    let after = before.edited(before.show.queued(.A, .C))
    #expect(after.queueAnchor == Item.A.id)
    let back = after.step(.command(.returnTo(Item.B.id, slide: 4)))
    #expect(back.state.playback?.item == .B)
    #expect(back.state.playback?.source == .item)
    #expect(back.state.playback?.position.slide == 4)
    #expect(back.state.queueAnchor == Item.A.id)
}

// MARK: - In every state

@Test(arguments: Column.allCases)
func queueReplacedInEveryState(column: Column) {
    let before = column.state
    let after = before.edited(before.show.queued(D))
    // Not the whole content: in TL the anchor kept with the start steps back as well.
    #expect(after.playback == before.playback)
    #expect(after.queueAnchor == nil)
}

// MARK: - Normalising

@Test func longDurationsShortened() {
    let after = Column.E.state.after(.showEdited(Show.fixture.changed {
        $0.settings.endGuardSeconds = 1e300
        $0.settings.transitionTimeoutSeconds = 1e300
    }))
    #expect(after.step(.input(.next)).effects.contains(.startTimer(.endGuard(3), seconds: 60)))
    #expect(after.step(.command(.goLoop)).effects.contains(.startTimer(.transition(PlaybackID(3)), seconds: 300)))
}

@Test(arguments: [Column.N, .P, .T])
func repeatedIDsNormalised(column: Column) {
    let before = column.state
    // Normalises to the show already there, so nothing changes.
    let after = before.edited(before.show.queued(.A, .B, .A, .C, .B))
    #expect(after == before)
}

@Test(arguments: [
    ("guard 0", 0.0, 10.0),
    ("guard negative", -1, 10),
    ("guard infinite", .infinity, 10),
    ("guard NaN, timeout 0", .nan, 0),
    ("guard 0, timeout negative", 0, -5),
    ("guard 0, timeout NaN", 0, .nan),
    ("guard 0, timeout infinite", 0, .infinity),
])
func unusableDurationsNormalised(name: String, guardSeconds: Double, timeout: Double) {
    let before = Column.E.state
    let event = ShowEvent.showEdited(before.show.changed {
        $0.settings.endGuardSeconds = guardSeconds
        $0.settings.transitionTimeoutSeconds = timeout
    })
    // Not through `edited`: NaN never equals itself, so the event cannot be compared.
    let step = before.step(event)
    #expect(step.state.show.settings == ShowSettings(endGuardSeconds: nil), "\(name)")
    #expect(step.state.content == before.content, "\(name)")
    #expect(step.effects.first == .persist, "\(name)")
    #expect(step.effects.count == 2, "\(name)")
    // No guard any more, and the start is timed with the default.
    let left = step.state.step(.input(.next))
    #expect(left.state.playback?.item == .B, "\(name)")
    #expect(left.effects.contains(.startTimer(.transition(PlaybackID(3)), seconds: 10)), "\(name)")
}

// MARK: - Decks to go back to

private let heldA = Item.A.changed { $0.endPolicy = .hold }

/// A deck removed while it is on: its copy is refreshed, the player on stage is not touched.
@Test func deckOnStageOutsideTheShowIsRefreshed() {
    let removed = Show.fixture.queued(.B)
    let before = presenting(.C).after(.showEdited(removed))
    let event = ShowEvent.showEdited(removed, resumable: [.C.noted])
    let step = before.step(event)
    #expect(step.effects == [.persist, .log(LogEntry(event: event, from: .presenting, to: .presenting, outcome: .handled))])
    var expected = before.playback
    expected?.item = .C.noted
    #expect(step.state.playback == expected) // with what the player was made from as before
    #expect(step.state.playback?.isOutdated == true)
    let left = step.state.after(.command(.goLoop))
    #expect(left.lastPresented == ResumePoint(item: .C.noted, slide: 4))
    #expect(left.started().after(.command(.returnTo(Item.C.id, slide: 4))).playback?.item == .C.noted)
}

/// Nobody has seen a starting player, so it starts again, as for a deck in the show.
@Test func startingDeckOutsideTheShowStartsFromTheNewCopy() {
    let removed = Show.fixture.queued(.B)
    let before = Column.L.state.after(.command(.goItem(Item.C.id))).after(.showEdited(removed))
    let after = before.after(.showEdited(removed, resumable: [.C.noted]))
    #expect(after.playback?.item == .C.noted && after.playback?.isOutdated == false)
    #expect(after.playback?.id != before.playback?.id && after.phase == .transitioning)
}

/// The show's own copy counts before one that is sent beside it.
@Test func theItemOfTheShowCountsBeforeACopy() {
    let show = Show.fixture.queued(.C.changed { $0.endPolicy = .hold })
    let after = presenting(.C).after(.showEdited(show, resumable: [.C.noted]))
    #expect(after.playback?.item == show.queue[0])
}

@Test(arguments: [
    ("both are of that deck", Item.A, .A, [.A.newSafe], .A.newSafe, .A.newSafe),
    ("only the interrupted one", .A, .B, [.A.newSafe], .A.newSafe, .B),
    ("only the last presented one", .A, .B, [.B.newSafe], .A, .B.newSafe),
    ("one each", .A, .B, [.B.newSafe, .A.noSafe], .A.noSafe, .B.newSafe),
    ("of another deck", .A, .A, [.C.newSafe], .A, .A),
    ("none", .A, .B, [], .A, .B),
    ("two versions of one deck", heldA, .A, [heldA.newSafe], heldA.newSafe, heldA.newSafe),
    ("two versions sent: the first counts", heldA, .A, [heldA.newSafe, .A.newSafe], heldA.newSafe, heldA.newSafe),
    ("nothing pending", nil, .A, [.A.newSafe], nil, .A.newSafe),
    ("nothing to go back to", nil, nil, [.A.newSafe], nil, nil),
] as [(String, Item?, Item?, [Item], Item?, Item?)])
func resumePointsRefreshed(name: String, interrupted: Item?, last: Item?, resumable: [Item],
                           newInterrupted: Item?, newLast: Item?) {
    for column in [Column.N, .L, .S] { // a deck is pending only while none is on
        var before = column.state
        let show = before.show.queued(.C) // neither deck is in the show any more
        before.show = show
        before.interruption = interrupted.map { Interruption(point: ResumePoint(item: $0, slide: 4), savedAt: 9, wasStarting: true) }
        before.lastPresented = last.map { ResumePoint(item: $0, slide: 6) }

        var expected = before.ignoringPreload
        expected.interruption?.point.item = newInterrupted ?? .A
        expected.lastPresented?.item = newLast ?? .A
        let event = ShowEvent.showEdited(show, resumable: resumable)
        let step = before.step(event)
        #expect(step.state.ignoringPreload == expected, "\(name), \(column)")
        #expect(step.effects.contains { $0 == .persist } == (step.state != before), "\(name), \(column)")
        // The refreshed copy is what starts.
        if let newInterrupted {
            #expect(step.state.after(.command(.returnTo(newInterrupted.id, slide: 4))).playback?.item == newInterrupted, "\(name)")
        }
        #expect(step.state.show == show, "\(name), \(column)")
    }
}
