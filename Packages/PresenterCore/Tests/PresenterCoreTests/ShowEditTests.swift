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

private extension Show {
    /// The same show with the item of that id replaced, wherever it is.
    func replacing(_ item: Item) -> Show {
        changed {
            $0.queue = $0.queue.map { $0.id == item.id ? item : $0 }
            if $0.loop?.id == item.id { $0.loop = item }
            if $0.situational?.id == item.id { $0.situational = item }
        }
    }
}

@Test(arguments: [
    (Column.L, Item.L), (.S, .S), (.T, .A), (.TL, .L), (.P, .A), (.G, .A), (.X, .A), (.BP, .A), (.BT, .A), (.FP, .A),
])
func stageItemRefreshed(column: Column, item: Item) {
    let before = column.state
    let after = before.edited(before.show.replacing(refreshed(item)))
    #expect(after.playback?.item == refreshed(item))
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
