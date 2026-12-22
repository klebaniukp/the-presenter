import Testing
@testable import PresenterCore

// Column G and the confirmEnd row of the state table are in TransitionTests.swift.

// MARK: - Helpers

private let confirmEnd = ShowEvent.command(.confirmEnd)

private func log(_ event: ShowEvent, _ before: ShowState, _ after: ShowState,
                 _ outcome: Outcome = .handled) -> ShowEffect {
    .log(LogEntry(event: event, from: before.phase, to: after.phase, outcome: outcome))
}

private func start(_ number: UInt64, _ source: ContentSource, _ item: Item, slide: Int = 1) -> [ShowEffect] {
    let id = PlaybackID(number)
    let request = PlaybackRequest(id: id, item: item, mode: .primary, slide: slide, loops: source != .item)
    return [.start(request), .startTimer(.transition(id), seconds: 10)]
}

private extension ShowState {
    /// The column's state with another end-guard setting; `nil` turns the guard off.
    func guardSeconds(_ seconds: Double?) -> ShowState {
        var copy = self
        copy.show.settings.endGuardSeconds = seconds
        return copy
    }

    var ended: ShowEvent { .player(currentID, .ended) }
}

// MARK: - The policy table

enum DeckEnd: String, CaseIterable, Sendable { case byNext, byEnded }

/// The columns of the policy table.
enum Queued: String, CaseIterable, Sendable {
    case moreInQueue, lastSituationalArmed, lastNotArmed, lastNoLoop

    func show(with deck: Item) -> Show {
        Show(loop: self == .lastNoLoop ? nil : .L, situational: .S,
             isSituationalArmed: self == .moreInQueue || self == .lastSituationalArmed,
             queue: self == .moreInQueue ? [deck, .B, .C] : [deck],
             settings: ShowSettings(endGuardSeconds: nil))
    }
}

enum PolicyResult: Sendable {
    case starts(ContentSource, Item)
    case empties // black, with the notice `noLoop`
    case stays
    case black
}

struct PolicyCase: Sendable, CustomTestStringConvertible {
    let policy: EndOfDeckPolicy
    let queued: Queued
    let end: DeckEnd
    let result: PolicyResult
    var testDescription: String { "\(policy) \(queued) \(end)" }
}

/// One row per policy, one result for each of `Queued.allCases`.
private func policyRow(_ policy: EndOfDeckPolicy, _ results: PolicyResult...) -> [PolicyCase] {
    precondition(results.count == Queued.allCases.count, "\(policy) needs one result per column")
    return zip(Queued.allCases, results).flatMap { queued, result in
        DeckEnd.allCases.map { PolicyCase(policy: policy, queued: queued, end: $0, result: result) }
    }
}

private let policyCases: [PolicyCase] = [
    // more in queue, last with situational armed, not armed, no loop either
    policyRow(.nextInQueue, .starts(.item, .B), .starts(.situational, .S), .starts(.loop, .L), .empties),
    policyRow(.fallback, .starts(.situational, .S), .starts(.situational, .S), .starts(.loop, .L), .empties),
    policyRow(.hold, .stays, .stays, .stays, .stays),
    policyRow(.black, .black, .black, .black, .black),
].flatMap { $0 }

/// From the end of the deck on Next, or from slide 4 on `ended`, with the guard off.
@Test(arguments: policyCases)
func policies(testCase: PolicyCase) {
    // The item's own policy, so that the default setting (next in queue) cannot answer for it.
    var deck = Item.A
    deck.endPolicy = testCase.policy
    var before = ShowState(show: testCase.queued.show(with: deck)).after(.command(.goItem(deck.id))).started()
    let slide = testCase.end == .byNext ? 10 : 4
    before = before.positionChanged(slide, isAtEnd: testCase.end == .byNext)

    let event: ShowEvent = testCase.end == .byNext ? .input(.next) : before.ended
    let step = before.step(event)
    let after = step.state
    let lastFrame: [ShowEffect] = testCase.end == .byEnded ? [.showCurtain(.lastFrame(PlaybackID(1)))] : []
    var expected = before // the deck on stage, for the results that do not leave it
    expected.content = .showing({
        var playback = before.playback!
        playback.hasEnded = testCase.end == .byEnded
        return playback
    }())

    switch testCase.result {
    case .starts(let source, let item):
        #expect(after.phase == .transitioning)
        #expect(after.playback?.source == source)
        #expect(after.playback?.item == item)
        #expect(after.lastPresented == ResumePoint(item: deck, slide: slide))
        #expect(step.effects == lastFrame + [.showCurtain(.asSeen), .stop(PlaybackID(1))] + start(2, source, item)
            + [.persist, log(event, before, after)])
    case .empties:
        #expect(after.content == .empty)
        #expect(after.lastPresented == ResumePoint(item: deck, slide: slide))
        #expect(step.effects == [.setCover(.black)] + lastFrame
            + [.stop(PlaybackID(1)), .notify(.noLoop), .persist, log(event, before, after)])
    case .stays:
        #expect(after == expected)
        if testCase.end == .byNext {
            #expect(step.outcome == .ignored(.heldAtEnd))
            #expect(step.effects == [log(event, before, after, .ignored(.heldAtEnd))])
        } else {
            #expect(step.effects == lastFrame + [.persist, log(event, before, after)])
        }
    case .black:
        expected.cover = .black
        #expect(after == expected)
        #expect(step.effects == [.setCover(.black)] + lastFrame + [.persist, log(event, before, after)])
    }
}

// MARK: - The guard

/// The first Next, or an `ended`, opens the guard; a second Next or `confirmEnd` leaves; the timer only closes it.
@Test(arguments: [DeckEnd.byNext, .byEnded], [ShowEvent.input(.next), confirmEnd])
func `guard`(opener: DeckEnd, confirm: ShowEvent) {
    // 5 s rather than the default, to see that the setting is what the timer gets.
    let before = (opener == .byNext ? Column.E : .P).state.guardSeconds(5)
    let event: ShowEvent = opener == .byNext ? .input(.next) : before.ended
    let lastFrame: [ShowEffect] = opener == .byEnded ? [.showCurtain(.lastFrame(PlaybackID(2)))] : []

    let opened = before.step(event)
    let open = opened.state
    #expect(open.playback?.id == PlaybackID(2))
    #expect(open.playback?.endGuard == 3)
    #expect(opened.effects == lastFrame
        + [.startTimer(.endGuard(3), seconds: 5), .persist, log(event, before, open)])

    let confirmed = open.step(confirm)
    #expect(confirmed.state.playback?.item == .B)
    #expect(confirmed.effects == [.cancelTimer(.endGuard(3)), .showCurtain(.asSeen), .stop(PlaybackID(2))]
        + start(4, .item, .B) + [.persist, log(confirm, open, confirmed.state)])

    let timeout = ShowEvent.timerFired(.endGuard(3))
    let closed = open.step(timeout)
    #expect(closed.state.content == open.content.withoutEndGuard)
    #expect(closed.effects == [.persist, log(timeout, open, closed.state)])
    #expect(closed.state.after(confirmEnd) == closed.state)

    let reopened = closed.state.step(.input(.next))
    #expect(reopened.state.playback?.id == PlaybackID(2))
    #expect(reopened.state.playback?.endGuard == 4)
    #expect(reopened.effects
        == [.startTimer(.endGuard(4), seconds: 5), .persist, log(.input(.next), closed.state, reopened.state)])

    let old = reopened.state.step(timeout)
    #expect(old.state == reopened.state)
    #expect(old.effects == [log(timeout, reopened.state, old.state, .ignored(.stale))])

    #expect(reopened.state.step(confirm).state.playback?.item == .B)
}

private extension Content {
    var withoutEndGuard: Content {
        guard case .showing(var playback) = self else { return self }
        playback.endGuard = nil
        return .showing(playback)
    }
}

/// An open guard after a press (column G, on slide 10) or after `ended` (slide 4).
enum Opened: Sendable {
    case byNext, byEnded

    var state: ShowState {
        switch self {
        case .byNext: Column.G.state
        case .byEnded: Column.P.state.player(.ended)
        }
    }
}

@Test(arguments: [
    ("previous", Opened.byNext, ShowEvent.input(.previous), true),
    ("black", .byNext, .input(.black), true),
    ("freeze", .byNext, .command(.freeze), true),
    ("returnTo", .byNext, .command(.returnTo(Item.A.id, slide: 7)), true),
    ("go command", .byNext, .command(.goLoop), true),
    ("position away from the end", .byNext,
     .player(PlaybackID(2), .positionChanged(Position(slide: 9, count: 10))), true),
    ("position still at the end", .byNext,
     .player(PlaybackID(2), .positionChanged(Position(slide: 10, count: 10, isAtEnd: true))), false),
    ("previous after ended", .byEnded, .input(.previous), true),
    ("black after ended", .byEnded, .input(.black), true),
    ("freeze after ended", .byEnded, .command(.freeze), true),
    ("returnTo after ended", .byEnded, .command(.returnTo(Item.A.id, slide: 7)), true),
])
func guardCancelled(name: String, opened: Opened, event: ShowEvent, cancels: Bool) {
    let before = opened.state
    #expect(before.playback?.endGuard == 3, "\(name)")
    let step = before.step(event)
    let cancelled = step.effects.filter { if case .cancelTimer(.endGuard) = $0 { true } else { false } }
    #expect(cancelled == (cancels ? [.cancelTimer(.endGuard(3))] : []), "\(name)")
    #expect(step.state.playback?.endGuard == (cancels ? nil : 3), "\(name)")
    if cancels {
        #expect(step.state.after(.timerFired(.endGuard(3))) == step.state, "\(name)")
    }
}

/// The player's own `ended` counts as the first press at most: it never confirms.
@Test(arguments: [Column.P, .E, .G])
func endedNeverConfirmsGuard(column: Column) {
    let before = column.state
    let first = before.step(before.ended)
    let held = first.state
    let token: UInt64 = 3
    var expected: [ShowEffect] = [.showCurtain(.lastFrame(PlaybackID(2)))]
    if column != .G { expected.append(.startTimer(.endGuard(token), seconds: 3)) }
    #expect(first.effects == expected + [.persist, log(before.ended, before, held)])
    #expect(held.playback?.id == PlaybackID(2))
    #expect(held.playback?.hasEnded == true)
    #expect(held.playback?.endGuard == token)

    let again = held.step(held.ended)
    #expect(again.state == held)
    #expect(again.effects == [log(held.ended, held, held, .ignored(.stale))])

    #expect(held.after(.input(.next)).playback?.item == .B)
}

/// The player was told to leave the last slide but has not reported its new position yet.
@Test(arguments: [
    ("previous", ShowEvent.input(.previous)), ("returnTo", .command(.returnTo(Item.A.id, slide: 3))),
], [Column.E, .G])
func nextBeforeThePositionReport(move: (name: String, event: ShowEvent), column: Column) {
    for seconds in [3, nil] as [Double?] {
        let moved = column.state.guardSeconds(seconds).after(move.event)
        let step = moved.step(.input(.next))
        #expect(step.state == moved)
        #expect(step.effects == [.send(PlaybackID(2), .next), log(.input(.next), moved, moved)])
        // Reported at the end again, Next ends the deck as before.
        let end = moved.positionChanged(10, isAtEnd: true).after(.input(.next))
        #expect(seconds == nil ? end.playback?.item == .B : end.playback?.endGuard != nil)
    }
}

// MARK: - Video

private let videoDeck: Item = {
    var item = Item.A
    item.kind = .video
    return item
}()

private let videoShow = Show(loop: .L, situational: .S, isSituationalArmed: true, queue: [videoDeck, .B])

/// The guard is about accidental presses: a video that runs out is not one.
@Test(arguments: [
    ("runs out before the end was reported", false, false),
    ("runs out at the end", true, false),
    ("runs out with the guard open", true, true),
])
func video(name: String, atEnd: Bool, pressed: Bool) {
    var before = ShowState(show: videoShow).after(.command(.goItem(videoDeck.id))).started()
    before = before.positionChanged(atEnd ? 10 : 4, isAtEnd: atEnd)
    var cancel: [ShowEffect] = []
    var number: UInt64 = 2
    if pressed {
        // A press on a video at its end is guarded like any other.
        let press = before.step(.input(.next))
        #expect(press.effects
            == [.startTimer(.endGuard(2), seconds: 3), .persist, log(.input(.next), before, press.state)], "\(name)")
        #expect(press.state.playback?.item == videoDeck, "\(name)")
        before = press.state
        cancel = [.cancelTimer(.endGuard(2))]
        number = 3
    }

    let step = before.step(before.ended)
    var effects: [ShowEffect] = [.showCurtain(.lastFrame(PlaybackID(1)))]
    effects += cancel
    effects += [.showCurtain(.asSeen), .stop(PlaybackID(1))] + start(number, .item, .B)
    effects += [.persist, log(before.ended, before, step.state)]
    #expect(step.effects == effects, "\(name)")
    #expect(step.state.playback?.item == .B, "\(name)")
}

/// The item is edited into another kind while it is on stage: the end is still that of the player that is running.
@Test(arguments: [
    ("a deck edited into a video keeps its guard", Item.A, videoDeck.moved, true),
    ("a video edited into a deck still goes on", videoDeck, .A.moved, false),
])
func kindEditedOnStage(name: String, running: Item, edited: Item, opensGuard: Bool) {
    let show = videoShow.replacing(running)
    let before = ShowState(show: show).after(.command(.goItem(running.id))).started().positionChanged(4)
        .after(.showEdited(show.replacing(edited)))
    let step = before.step(before.ended)
    var effects: [ShowEffect] = [.showCurtain(.lastFrame(PlaybackID(1)))]
    if opensGuard {
        effects.append(.startTimer(.endGuard(2), seconds: 3))
    } else {
        effects += [.showCurtain(.asSeen), .stop(PlaybackID(1))] + start(2, .item, .B)
    }
    effects += [.persist, log(before.ended, before, step.state)]
    #expect(step.effects == effects, "\(name)")
    #expect(step.state.playback?.item == (opensGuard ? edited : .B), "\(name)")
    #expect(step.state.playback?.endGuard == (opensGuard ? 2 : nil), "\(name)")
}

// MARK: - Under a cover

@Test(arguments: [
    ("black, revealed by black", ShowEvent.input(.black), ShowEvent.input(.black)),
    ("black, revealed by next", .input(.black), .input(.next)),
    ("black, revealed by previous", .input(.black), .input(.previous)),
    ("freeze, revealed by freeze", .command(.freeze), .command(.freeze)),
], [3.0, nil] as [Double?])
func endedUnderCover(covering: (name: String, cover: ShowEvent, reveal: ShowEvent), seconds: Double?) {
    let covered = Column.P.state.guardSeconds(seconds).after(covering.cover)
    let ended = covered.step(covered.ended)
    #expect(ended.effects
        == [.showCurtain(.lastFrame(PlaybackID(2))), .persist, log(covered.ended, covered, ended.state)])
    #expect(ended.state.cover == covered.cover)
    #expect(ended.state.playback?.id == PlaybackID(2))
    #expect(ended.state.playback?.endGuard == nil)

    let held = ended.state.after(covering.reveal)
    #expect(held.cover == Cover.none)
    #expect(held.content == ended.state.content)

    var after = held.after(.input(.next))
    if seconds != nil {
        #expect(after.playback?.id == PlaybackID(2))
        #expect(after.playback?.endGuard == 3)
        after = after.after(.input(.next))
    }
    #expect(after.playback?.item == .B)
}

// MARK: - Policies on a deck that stays

@Test func policyEditedToHold() {
    var before = Column.G.state
    before.show.settings.defaultEndPolicy = .hold
    let step = before.step(confirmEnd)
    var expected = before
    expected.content = before.content.withoutEndGuard
    #expect(step.state == expected)
    #expect(step.outcome == .handled)
    #expect(step.effects == [.cancelTimer(.endGuard(3)), .persist, log(confirmEnd, before, step.state)])
}

@Test(arguments: [("guard off", nil), ("guard on", 3)] as [(String, Double?)])
func blackPolicy(name: String, seconds: Double?) {
    var deck = Column.E.state.guardSeconds(seconds)
    deck.show.settings.defaultEndPolicy = .black

    /// One Next with the guard off; two with it on.
    func leave(_ state: ShowState) -> ShowState {
        let first = state.after(.input(.next))
        guard seconds != nil else { return first }
        #expect(first.outputCover == .none, "\(name)")
        return first.after(.input(.next))
    }

    let black = leave(deck)
    #expect(black.outputCover == .black, "\(name)")
    #expect(black.content == deck.content, "\(name)")

    let revealed = black.step(.input(.next))
    #expect(revealed.state.outputCover == Cover.none, "\(name)")
    #expect(revealed.state.content == deck.content, "\(name)")
    #expect(revealed.effects == [.setCover(.none), .persist, log(.input(.next), black, revealed.state)], "\(name)")

    let again = leave(revealed.state)
    #expect(again.outputCover == .black, "\(name)")
    #expect(again.content == deck.content, "\(name)")
}
