import Testing
@testable import PresenterCore

// MARK: - The state table

/// A table event. Player and timer events are addressed to the column's current player.
enum TableEvent: Sendable {
    case input(InputAction)
    case command(String, OperatorCommand)
    case started, positionChanged, ended, failed, staleFailed, transitionTimeout, guardTimeout
    case edit(String, Show)

    var name: String {
        switch self {
        case .input(let action): action.rawValue
        case .command(let name, _): name
        case .started: "started(5)"
        case .positionChanged: "positionChanged(5)"
        case .ended: "ended"
        case .failed: "failed"
        case .staleFailed: "stale failed"
        case .transitionTimeout: "transition timeout"
        case .guardTimeout: "guard timeout"
        case .edit(let name, _): name
        }
    }

    /// Why the player counts as failed, when this event makes a start or a player fail.
    var failureReason: String? {
        switch self {
        case .failed: "boom"
        case .ended: "ended before it was shown"
        case .transitionTimeout: "timed out"
        case .input, .command, .started, .positionChanged, .staleFailed, .guardTimeout, .edit: nil
        }
    }

    func event(in column: Column) -> ShowEvent {
        let id = column.state.currentID
        return switch self {
        case .input(let action): .input(action)
        case .command(_, let command): .command(command)
        case .edit(_, let show): .showEdited(show)
        case .started: .player(id, .started(Position(slide: 5, count: 10)))
        case .positionChanged: .player(id, .positionChanged(Position(slide: 5, count: 10)))
        case .ended: .player(id, .ended)
        case .failed: .player(id, .failed(reason: "boom"))
        case .staleFailed: .player(column.staleID, .failed(reason: "boom"))
        case .transitionTimeout: .timerFired(.transition(id))
        // The open guard's token; else the last one handed out, which in column X is the guard that ran out.
        case .guardTimeout: .timerFired(.endGuard(column.state.playback?.endGuard ?? column.state.lastToken))
        }
    }
}

/// What a table cell says happens. A cell that is not ignored leaves no cover unless it is `under` one.
indirect enum Cell: Sendable {
    case ignored(IgnoreReason) // "– reason"
    case untouched // handled, but nothing changes: cover and open guard included
    case to(ContentSource, Item, slide: Int = 1, mode: PlaybackMode = .primary) // "to A1", "to A4s"
    case send(PlayerCommand) // "A4 (send goTo(slide: 7))"; previous and goTo leave the end of the deck
    case shown(slide: Int) // on stage: "A5", "L5"
    case stillStarting // "to A1 (count 10)" from a position report: the same start, still at the slide asked for
    case ended // "A4 ended (curtain:last)"
    case stays // "A4", "A10 ended", or "to A1" for a start that goes on: the content is not touched
    case opensGuard // "A10 guard", "A10 ended guard" after a press
    case endedGuard // "A4 ended guard (curtain:last)": the deck ended and the guard is open, newly or still
    case guardRanOut // "A10" after the guard's timer: closed, the deck stays
    case confirms(Cell) // the open guard is confirmed: its timer is cancelled before anything else
    case under(Cover, Cell) // "+black", "+frozen"
}

extension Column {
    var currentNumber: UInt64? {
        switch self {
        case .N: nil
        case .L, .S: 1
        case .T, .P, .E, .G, .X, .BP, .BT, .FP, .FX: 2
        case .TL: 3
        }
    }

    /// An id that is not the current one; a really stopped player's where the column has one.
    var staleID: PlaybackID {
        switch self {
        case .L, .S: PlaybackID(99)
        case .TL: PlaybackID(2)
        case .N, .T, .P, .E, .G, .X, .BP, .BT, .FP, .FX: PlaybackID(1)
        }
    }

    /// The effects that take the current content off the stage.
    var teardown: [ShowEffect] {
        guard let number = currentNumber else { return [] }
        let id = PlaybackID(number)
        return switch self {
        case .T, .TL, .BT: [.cancelTimer(.transition(id)), .stop(id)]
        default: [.stop(id)]
        }
    }

    /// The `lastPresented` that leaving this column records.
    var deckLeft: ResumePoint? {
        switch self {
        case .P, .BP, .FP: ResumePoint(item: .A, slide: 4)
        case .E, .G, .X, .FX: ResumePoint(item: .A, slide: 10)
        case .N, .L, .S, .T, .TL, .BT: nil
        }
    }
}

struct TableCase: Sendable, CustomTestStringConvertible {
    let column: Column
    let event: TableEvent
    let cell: Cell
    var testDescription: String { "\(event.name) in \(column)" }

    /// The resulting state, the effects before `persist` and `log`, and the outcome.
    func expected(from before: ShowState) -> (state: ShowState, effects: [ShowEffect], outcome: Outcome) {
        if case .ignored(let reason) = cell { return (before, [], .ignored(reason)) }
        if case .untouched = cell { return (before, [], .handled) }
        var (cover, action, confirmed) = (Cover.none, cell, false)
        if case .under(let above, let inner) = cell { (cover, action) = (above, inner) }
        if case .confirms(let inner) = action { (action, confirmed) = (inner, true) }
        var state = before
        state.cover = cover
        var effects: [ShowEffect] = []
        // A handled event closes an open guard and cancels its timer,
        // unless the cell says the deck ended or the timer closed it.
        var cancel: [ShowEffect] = []
        if var playback = before.playback, let token = playback.endGuard {
            switch action {
            case .endedGuard: break
            default:
                playback.endGuard = nil
                state.content = .showing(playback)
                if case .guardRanOut = action {} else { cancel = [.cancelTimer(.endGuard(token))] }
            }
        }
        switch action {
        case .ignored, .untouched, .under, .confirms: fatalError("not an action: \(testDescription)")
        case .to(let source, let item, let slide, let mode):
            let number = before.lastToken + 1
            let id = PlaybackID(number)
            let playback = Playback(id: id, source: source, item: item, mode: mode, position: Position(slide: slide),
                                    loaded: item.playerInputs(for: mode))
            state.lastToken = number
            // In T and BT nobody has seen A yet, so the anchor is still the one from before it.
            let anchor = [.T, .BT].contains(column) ? nil : before.queueAnchor
            state.content = .transitioning(Transition(from: before.phase, to: playback, anchorBefore: anchor))
            state.queueAnchor = source == .item ? item.id : anchor
            state.lastPresented = column.deckLeft ?? before.lastPresented
            let request = PlaybackRequest(id: id, item: item, mode: mode, slide: slide, loops: source != .item)
            // A failure is reported before anything else happens.
            if let old = before.playback, let reason = event.failureReason {
                effects.append(.notify(.playbackFailed(old.item.id, old.mode, reason: reason)))
            }
            effects += confirmed ? cancel + [.showCurtain(.asSeen)] : [.showCurtain(.asSeen)] + cancel
            effects += column.teardown
            effects += [.start(request), .startTimer(.transition(id), seconds: 10)]
        case .send(let command):
            effects = cancel + [.send(before.currentID, command)]
            if command != .next {
                var playback = state.playback!
                playback.position.isAtEnd = false
                state.content = .showing(playback)
            }
        case .shown(let slide):
            var playback = state.playback!
            playback.position = Position(slide: slide, count: 10)
            state.content = .showing(playback)
            effects = cancel
            if case .transitioning = before.content { effects = [.cancelTimer(.transition(playback.id)), .hideCurtain] }
        case .stillStarting:
            guard case .transitioning(var transition) = before.content else { fatalError("not starting: \(column)") }
            transition.to.position.count = 10
            state.content = .transitioning(transition)
        case .ended:
            var playback = before.playback!
            playback.hasEnded = true
            state.content = .showing(playback)
            effects = [.showCurtain(.lastFrame(playback.id))]
        case .stays: effects = cancel
        case .opensGuard:
            var playback = before.playback!
            state.lastToken = before.lastToken + 1
            playback.endGuard = state.lastToken
            state.content = .showing(playback)
            effects = [.startTimer(.endGuard(state.lastToken), seconds: 3)]
        case .endedGuard:
            var playback = before.playback!
            playback.hasEnded = true
            effects = [.showCurtain(.lastFrame(playback.id))]
            if playback.endGuard == nil {
                state.lastToken = before.lastToken + 1
                playback.endGuard = state.lastToken
                effects.append(.startTimer(.endGuard(state.lastToken), seconds: 3))
            }
            state.content = .showing(playback)
        case .guardRanOut: break
        }
        // Cover first when hiding, last when revealing.
        if state.outputCover != before.outputCover {
            effects.insert(.setCover(state.outputCover), at: state.outputCover == .none ? effects.endIndex : 0)
        }
        return (state, effects, .handled)
    }

    func expectedPhase(from before: ShowState) -> ShowPhase {
        switch cell {
        case .ignored, .untouched: before.phase
        case .under(.frozen, _): .frozen
        case .under: .black
        case .to, .stillStarting, .confirms: .transitioning
        case .shown, .send, .ended, .stays, .opensGuard, .endedGuard, .guardRanOut:
            // Uncovered: the phase is that of what is underneath.
            if case .transitioning = before.content, case .stays = cell {
                .transitioning
            } else {
                switch before.playback?.source {
                case .loop: .loop
                case .situational: .situational
                default: .presenting
                }
            }
        }
    }
}

/// One table row: a cell for each column, in the order N, L, S, T, TL, P, E, G, X, BP, BT, FP, FX.
private func row(_ event: TableEvent, _ cells: Cell...) -> [TableCase] {
    precondition(cells.count == Column.allCases.count, "\(event.name) needs one cell per column")
    return zip(Column.allCases, cells).map { TableCase(column: $0, event: event, cell: $1) }
}

private let toLoop = Cell.to(.loop, .L)
private let toSituational = Cell.to(.situational, .S)
private let toA = Cell.to(.item, .A)
private let toB = Cell.to(.item, .B)
private let toC = Cell.to(.item, .C)
private let toA7 = Cell.to(.item, .A, slide: 7)
private let toASafe = Cell.to(.item, .A, mode: .safeMode)
private let toLoopSafe = Cell.to(.loop, .L, mode: .safeMode)
private let toSituationalSafe = Cell.to(.situational, .S, mode: .safeMode)
private let there = Cell.ignored(.alreadyThere)
private let busy = Cell.ignored(.transitioning)
private let stale = Cell.ignored(.stale)
private let goTo7 = Cell.send(.goTo(slide: 7))
private let nothing = Cell.ignored(.nothingToShow)
private let away = Cell.ignored(.notPresenting)
private let noGuard = Cell.ignored(.noEndGuard)
private let none = Cell.ignored(.unavailable)
private let iced = Cell.ignored(.frozen)
private let next = Cell.send(.next)
private let back = Cell.send(.previous)
private let same = Cell.stays
private let opens = Cell.opensGuard
private let endedGuard = Cell.endedGuard
private let confirmsToB = Cell.confirms(toB)
private let black = Cell.under(.black, .stays)
private let frozen = Cell.under(.frozen, .stays)
private func onBlack(_ cell: Cell) -> Cell { .under(.black, cell) }
private func onFrozen(_ cell: Cell) -> Cell { .under(.frozen, cell) }

private let inputCases: [TableCase] = [
    // Three lines per event: N, L, S, T, then TL, P, E, G, X, then BP, BT, FP, FX.
    row(.input(.next),
        nothing, away, away, busy,
        busy, next, opens, confirmsToB, opens,
        same, same, iced, iced),
    row(.input(.previous),
        nothing, away, away, busy,
        busy, back, back, back, .to(.item, .A, slide: 10),
        same, same, iced, iced),
    row(.input(.black),
        nothing, black, black, black,
        black, black, black, black, black,
        same, same, black, black),
    row(.command("freeze", .freeze),
        nothing, frozen, frozen, frozen,
        frozen, frozen, frozen, frozen, frozen,
        nothing, nothing, same, same),
].flatMap { $0 }

private let commandCases: [TableCase] = [
    // Three lines per event: N, L, S, T, then TL, P, E, G, X, then BP, BT, FP, FX.
    row(.command("goLoop", .goLoop),
        toLoop, there, toLoop, toLoop,
        there, toLoop, toLoop, toLoop, toLoop,
        toLoop, toLoop, toLoop, toLoop),
    row(.command("goSituational", .goSituational),
        toSituational, toSituational, there, toSituational,
        toSituational, toSituational, toSituational, toSituational, toSituational,
        toSituational, toSituational, toSituational, toSituational),
    row(.command("goNextInQueue", .goNextInQueue),
        toA, toA, toA, busy,
        toB, toB, toB, toB, toB,
        toB, busy, toB, toB),
    row(.command("goItem(A)", .goItem(Item.A.id)),
        toA, toA, toA, there,
        toA, there, there, there, toA,
        same, same, same, toA),
    row(.command("goItem(C)", .goItem(Item.C.id)),
        toC, toC, toC, toC,
        toC, toC, toC, toC, toC,
        toC, toC, toC, toC),
    row(.command("returnTo(A,7)", .returnTo(Item.A.id, slide: 7)),
        toA7, toA7, toA7, toA7,
        toA7, goTo7, goTo7, goTo7, toA7,
        goTo7, toA7, goTo7, toA7),
    row(.command("confirmEnd", .confirmEnd),
        noGuard, noGuard, noGuard, noGuard,
        noGuard, noGuard, noGuard, confirmsToB, noGuard,
        noGuard, noGuard, noGuard, noGuard),
    row(.command("dismissResume", .dismissResume), // no column has one to dismiss
        none, none, none, none,
        none, none, none, none, none,
        none, none, none, none),
].flatMap { $0 }

private let playerCases: [TableCase] = [
    // Three lines per event: N, L, S, T, then TL, P, E, G, X, then BP, BT, FP, FX.
    row(.started,
        stale, stale, stale, .shown(slide: 5),
        .shown(slide: 5), stale, stale, stale, stale,
        stale, onBlack(.shown(slide: 5)), stale, stale),
    row(.positionChanged,
        stale, .shown(slide: 5), .shown(slide: 5), .stillStarting,
        .stillStarting, .shown(slide: 5), .shown(slide: 5), .shown(slide: 5), stale,
        onBlack(.shown(slide: 5)), onBlack(.stillStarting), onFrozen(.shown(slide: 5)), stale),
    row(.ended,
        stale, .ended, .ended, toASafe,
        toLoopSafe, endedGuard, endedGuard, endedGuard, stale,
        onBlack(.ended), onBlack(toASafe), onFrozen(.ended), stale),
    row(.failed,
        stale, toLoopSafe, toSituationalSafe, toASafe,
        toLoopSafe, .to(.item, .A, slide: 4, mode: .safeMode), .to(.item, .A, slide: 10, mode: .safeMode),
        .to(.item, .A, slide: 10, mode: .safeMode), stale,
        onBlack(.to(.item, .A, slide: 4, mode: .safeMode)), onBlack(toASafe),
        onFrozen(.to(.item, .A, slide: 4, mode: .safeMode)), stale),
    row(.staleFailed,
        stale, stale, stale, stale,
        stale, stale, stale, stale, stale,
        stale, stale, stale, stale),
    row(.transitionTimeout,
        stale, stale, stale, toASafe,
        toLoopSafe, stale, stale, stale, stale,
        stale, onBlack(toASafe), stale, stale),
    row(.guardTimeout,
        stale, stale, stale, stale,
        stale, stale, stale, .guardRanOut, stale,
        stale, stale, stale, stale),
].flatMap { $0 }

private let kept = Cell.untouched

private let editCases: [TableCase] = [
    // Three lines per event: N, L, S, T, then TL, P, E, G, X, then BP, BT, FP, FX.
    row(.edit("showEdited(same show)", .fixture),
        kept, kept, kept, kept,
        kept, kept, kept, kept, kept,
        kept, kept, kept, kept),
].flatMap { $0 }

private func check(_ testCase: TableCase) {
    let before = testCase.column.state
    let event = testCase.event.event(in: testCase.column)
    let step = before.step(event)
    let expected = testCase.expected(from: before)
    let phase = testCase.expectedPhase(from: before)

    var effects = expected.effects
    if expected.state != before { effects.append(.persist) }
    effects.append(.log(LogEntry(event: event, from: before.phase, to: phase, outcome: expected.outcome)))

    #expect(step.state.ignoringPreload == expected.state.ignoringPreload)
    #expect(step.state.phase == phase)
    #expect(step.effects == effects)
    #expect(step.outcome == expected.outcome)
}

@Test(arguments: commandCases)
func goCommands(testCase: TableCase) {
    check(testCase)
}

@Test(arguments: editCases)
func edits(testCase: TableCase) {
    check(testCase)
}

@Test(arguments: playerCases)
func playerEvents(testCase: TableCase) {
    check(testCase)
}

@Test(arguments: inputCases)
func inputs(testCase: TableCase) {
    check(testCase)
}

/// Guards the builders themselves: every expectation above is relative to these states.
@Test(arguments: [
    (Column.N, ShowPhase.black, nil, nil, nil),
    (.L, .loop, Item.L.id, 1, 1),
    (.S, .situational, Item.S.id, 1, 1),
    (.T, .transitioning, Item.A.id, 2, 1),
    (.TL, .transitioning, Item.L.id, 3, 1),
    (.P, .presenting, Item.A.id, 2, 4),
    (.E, .presenting, Item.A.id, 2, 10),
    (.G, .presenting, Item.A.id, 2, 10),
    (.X, .presenting, Item.A.id, 2, 10),
    (.BP, .black, Item.A.id, 2, 4),
    (.BT, .black, Item.A.id, 2, 1),
    (.FP, .frozen, Item.A.id, 2, 4),
    (.FX, .frozen, Item.A.id, 2, 10),
] as [(Column, ShowPhase, ItemID?, UInt64?, Int?)])
func tableColumns(column: Column, phase: ShowPhase, item: ItemID?, number: UInt64?, slide: Int?) {
    let state = column.state
    #expect(state.phase == phase)
    #expect(state.playback?.item.id == item)
    #expect(state.playback?.id == number.map { PlaybackID($0) })
    #expect(state.playback?.position.slide == slide)
    #expect(state.playback?.position.isAtEnd == slide.map { _ in [.E, .G, .X, .FX].contains(column) })
    #expect(state.playback?.hasEnded == slide.map { _ in [.X, .FX].contains(column) })
    #expect(state.playback?.endGuard == (column == .G ? 3 : nil))
    // G and the columns built from X have handed out one token for a guard.
    #expect(state.lastToken == ([.G, .X, .FX].contains(column) ? 3 : number ?? 0))
    #expect(state.queueAnchor == ([.T, .TL, .P, .E, .G, .X, .BP, .BT, .FP, .FX].contains(column) ? Item.A.id : nil))
    #expect(state.lastPresented == (column == .TL ? ResumePoint(item: .A, slide: 4) : nil))
}

// MARK: - Commands

private let noLoop = Show(situational: .S, queue: [.A])
private let noSituational = Show(loop: .L, queue: [.A])

@Test(arguments: [
    ("no loop", ShowState(show: noLoop), OperatorCommand.goLoop, OperatorNotice.noLoop),
    ("no situational", ShowState(show: noSituational), .goSituational, .noSituational),
    ("empty queue", ShowState(show: Show(loop: .L)), .goNextInQueue, .queueFinished),
    ("queue finished", Column.N.state.after(.command(.goItem(Item.C.id))).started(), .goNextInQueue, .queueFinished),
])
func refusedCommands(name: String, before: ShowState, command: OperatorCommand, notice: OperatorNotice) {
    let step = before.step(.command(command))
    let log = LogEntry(event: .command(command), from: before.phase, to: before.phase, outcome: .ignored(.unavailable))
    #expect(step.state == before, "\(name)")
    #expect(step.effects == [.notify(notice), .log(log)], "\(name)")
}

/// Column L with the loop taken out of the show.
private let loopRemoved: ShowState = {
    var state = Column.L.state
    state.show.loop = nil
    return state
}()

private func removingA(_ column: Column) -> ShowState {
    var state = column.state
    state.show.queue.removeAll { $0.id == Item.A.id }
    return state
}

/// Where a go command for an id ends up.
enum Resolution: Sendable {
    case starts(ContentSource, Item, slide: Int)
    case sends(PlayerCommand)
    case alreadyThere
    case unknown(ItemID)
}

private let unknownID = ItemID()

@Test(arguments: [
    ("loop id", Column.N.state, OperatorCommand.goItem(Item.L.id), Resolution.starts(.loop, .L, slide: 1)),
    ("situational id", Column.N.state, .goItem(Item.S.id), .starts(.situational, .S, slide: 1)),
    ("loop id with a slide", Column.N.state, .returnTo(Item.L.id, slide: 3), .starts(.loop, .L, slide: 3)),
    ("slide below 1", Column.N.state, .returnTo(Item.A.id, slide: 0), .starts(.item, .A, slide: 1)),
    ("slide below 1, on stage", Column.P.state, .returnTo(Item.A.id, slide: 0), .sends(.goTo(slide: 1))),
    ("removed loop, on stage, returnTo", loopRemoved, .returnTo(Item.L.id, slide: 3), .sends(.goTo(slide: 3))),
    ("removed loop, on stage, goItem", loopRemoved, .goItem(Item.L.id), .alreadyThere),
    ("removed, on stage, returnTo", removingA(.P), .returnTo(Item.A.id, slide: 7), .sends(.goTo(slide: 7))),
    ("removed, on stage, goItem", removingA(.P), .goItem(Item.A.id), .alreadyThere),
    ("removed, last presented", removingA(.TL), .returnTo(Item.A.id, slide: 4), .starts(.item, .A, slide: 4)),
    ("unknown, goItem", Column.P.state, .goItem(unknownID), .unknown(unknownID)),
    ("unknown, returnTo", Column.P.state, .returnTo(unknownID, slide: 2), .unknown(unknownID)),
])
func resolve(name: String, before: ShowState, command: OperatorCommand, expected: Resolution) {
    let step = before.step(.command(command))
    let log = step.effects.last
    switch expected {
    case .starts(let source, let item, let slide):
        #expect(step.state.playback?.source == source, "\(name)")
        #expect(step.state.playback?.item == item, "\(name)")
        #expect(step.state.playback?.position.slide == slide, "\(name)")
        #expect(step.state.queueAnchor == (source == .item ? Item.A.id : nil), "\(name)")
        #expect(step.outcome == .handled, "\(name)")
    case .sends(let command):
        #expect(step.state == before, "\(name)")
        #expect(step.effects == [.send(before.currentID, command), log!], "\(name)")
    case .alreadyThere:
        #expect(step.state == before, "\(name)")
        #expect(step.effects == [log!], "\(name)")
        #expect(step.outcome == .ignored(.alreadyThere), "\(name)")
    case .unknown(let id):
        #expect(step.state == before, "\(name)")
        #expect(step.effects == [.notify(.unknownItem(id)), log!], "\(name)")
        #expect(step.outcome == .ignored(.unavailable), "\(name)")
    }
}

@Test(arguments: [
    ("goItem sets it", Column.N.state.after(.command(.goItem(Item.C.id))), Item.C.id),
    ("goNextInQueue sets it", Column.P.state.after(.command(.goNextInQueue)), Item.B.id),
    ("loop leaves it", Column.P.state.after(.command(.goLoop)).started(), Item.A.id),
    ("situational leaves it", Column.P.state.after(.command(.goSituational)).started(), Item.A.id),
    ("failed start keeps it", Column.P.state.after(.command(.goItem(Item.C.id))).failed().failed(), Item.C.id),
    ("cancelled for the loop", Column.T.state.after(.command(.goLoop)), nil),
    ("cancelled for situational", Column.T.state.after(.command(.goSituational)), nil),
    ("cancelled under black", Column.BT.state.after(.command(.goLoop)), nil),
    ("cancelled after a deck", Column.P.state.after(.command(.goNextInQueue)).after(.command(.goLoop)), Item.A.id),
    ("cancelled after a deck ended", Column.G.state.after(.input(.next)).after(.command(.goLoop)), Item.A.id),
    ("cancelled for another item, also cancelled",
     Column.P.state.after(.command(.goItem(Item.C.id))).after(.command(.goItem(Item.B.id))).after(.command(.goLoop)), Item.A.id),
    ("cancelled at another slide", Column.T.state.after(.command(.returnTo(Item.A.id, slide: 7))).after(.command(.goLoop)), nil),
    ("cancelled while retrying in safe mode", Column.T.state.failed().after(.command(.goLoop)), nil),
    ("cancelled while recovering a deck that was seen", Column.P.state.failed().after(.command(.goLoop)), Item.A.id),
    ("cancelled fallback of a failed start", Column.T.state.failed().failed().after(.command(.goLoop)), Item.A.id),
] as [(String, ShowState, ItemID?)])
func anchor(name: String, state: ShowState, expected: ItemID?) {
    #expect(state.queueAnchor == expected, "\(name)")
}

/// Nobody saw the cancelled deck, so Next in queue brings it, not the one after it.
@Test(arguments: [("the first deck", Column.L.state, Item.A), ("a later deck", Column.P.state, .B)])
func cancelledStartIsNextAgain(name: String, before: ShowState, deck: Item) {
    let starting = before.after(.command(.goNextInQueue))
    #expect(starting.playback?.item == deck, "\(name)")
    let cancelled = starting.after(.command(.goLoop)).started()
    #expect(cancelled.after(.command(.goNextInQueue)).playback?.item == deck, "\(name)")
}

/// A player may open on slide 1 before it jumps. The slide that was asked for is what a retry starts at.
@Test func reportWhileStartingKeepsTheRequestedSlide() {
    let command = ShowEvent.command(.returnTo(Item.A.id, slide: 7))
    let starting = Column.L.state.after(command).positionChanged(1, isAtEnd: true)
    #expect(starting.playback?.position == Position(slide: 7, count: 10))
    #expect(starting.step(command).outcome == .ignored(.alreadyThere))
    let retry = starting.after(.timerFired(.transition(starting.currentID)))
    #expect(retry.playback?.mode == .safeMode)
    #expect(retry.playback?.position.slide == 7)
}

/// A in safe mode on slide 4, and ended there.
private let endedSafeA = Column.P.state.failed().started().player(.ended)

@Test(arguments: [
    ("previous", ShowEvent.input(.previous), 4, PlaybackMode.safeMode),
    ("returnTo", .command(.returnTo(Item.A.id, slide: 3)), 3, .safeMode),
    ("goItem starts over", .command(.goItem(Item.A.id)), 1, .primary),
])
func backIntoADeckThatEndedInSafeMode(name: String, event: ShowEvent, slide: Int, mode: PlaybackMode) {
    let request = PlaybackRequest(id: PlaybackID(5), item: .A, mode: mode, slide: slide, loops: false)
    #expect(endedSafeA.step(event).effects.contains(.start(request)), "\(name)")
}

@Test func configuredTransitionTimeout() {
    var state = Column.N.state
    state.show.settings.transitionTimeoutSeconds = 25
    #expect(state.step(.command(.goLoop)).effects.contains(.startTimer(.transition(PlaybackID(1)), seconds: 25)))
}

/// A starting A at slide 4 in safe mode.
private let startingSafeA = Column.P.state.failed()

@Test(arguments: [
    ("primary, same slide", Column.T.state, 1, PlaybackMode.primary, false),
    ("primary, other slide", Column.T.state, 7, .primary, true),
    ("safe mode, same slide", startingSafeA, 4, .safeMode, false),
    ("safe mode, other slide", startingSafeA, 7, .safeMode, true),
])
func returnToWhileStarting(name: String, before: ShowState, slide: Int, mode: PlaybackMode, restarts: Bool) {
    let command = OperatorCommand.returnTo(Item.A.id, slide: slide)
    let step = before.step(.command(command))
    let outcome = restarts ? Outcome.handled : .ignored(.alreadyThere)
    let log = LogEntry(event: .command(command), from: .transitioning, to: .transitioning, outcome: outcome)
    guard restarts else {
        #expect(step.state == before, "\(name)")
        #expect(step.effects == [.log(log)], "\(name)")
        return
    }
    let old = before.currentID
    let new = PlaybackID(old.rawValue + 1)
    let request = PlaybackRequest(id: new, item: .A, mode: mode, slide: slide, loops: false)
    #expect(step.effects == [
        .showCurtain(.asSeen), .cancelTimer(.transition(old)), .stop(old),
        .start(request), .startTimer(.transition(new), seconds: 10), .persist, .log(log),
    ], "\(name)")
    #expect(step.state.playback?.mode == mode, "\(name)")
    #expect(step.state.playback?.position.slide == slide, "\(name)")
}

// MARK: - The pending resume

private let pendingA = Interruption(point: ResumePoint(item: .A, slide: 4), savedAt: 1_800_000_000, wasStarting: false)

/// The column as it is after a restart that found A interrupted. Only for columns without a deck on.
private func pending(_ column: Column) -> ShowState {
    var state = column.state
    state.interruption = pendingA
    return state
}

/// Only a deck that starts, or the operator, ends the offer.
@Test(arguments: [
    ("loop", .N, [.command(.goLoop)], true),
    ("loop shown", .TL, [.player(PlaybackID(3), .started(Position(slide: 1)))], true),
    ("loop by its id", .S, [.command(.returnTo(Item.L.id, slide: 1))], true),
    ("situational", .L, [.command(.goSituational)], true),
    ("loop fails, down to black", .L, [.player(PlaybackID(1), .failed(reason: "boom")), .timerFired(.transition(PlaybackID(2)))], true),
    ("black and back", .L, [.input(.black), .input(.black)], true),
    ("freeze", .L, [.command(.freeze)], true),
    ("edit", .L, [.showEdited(Show(loop: .L))], true),
    ("clicker over the loop", .L, [.input(.next)], true),
    ("unknown item", .L, [.command(.goItem(unknownID))], true),
    ("the deck itself", .L, [.command(.returnTo(Item.A.id, slide: 4))], false),
    ("another deck", .L, [.command(.goItem(Item.C.id))], false),
    ("next in queue", .N, [.command(.goNextInQueue)], false),
    ("a deck that then fails", .L, [.command(.goItem(Item.C.id)), .player(PlaybackID(2), .failed(reason: "boom")),
                                    .player(PlaybackID(3), .failed(reason: "boom"))], false),
    ("dismissed", .L, [.command(.dismissResume)], false),
] as [(String, Column, [ShowEvent], Bool)])
func interruption(name: String, column: Column, events: [ShowEvent], stays: Bool) {
    let state = events.reduce(pending(column)) { $0.after($1) }
    #expect(state.interruption == (stays ? pendingA : nil), "\(name)")
}

/// Dismissing touches nothing else, whatever is on stage; a second one finds nothing.
@Test(arguments: [Column.N, .L, .S, .TL])
func dismissResume(column: Column) {
    let step = pending(column).step(.command(.dismissResume))
    let phase = column.state.phase
    let log = LogEntry(event: .command(.dismissResume), from: phase, to: phase, outcome: .handled)
    #expect(step.state == column.state)
    #expect(step.effects == [.persist, .log(log)])
    #expect(step.state.step(.command(.dismissResume)).outcome == .ignored(.unavailable))
}

// MARK: - Covers

@Test func coverOrder() {
    let reveal = Column.N.state.step(.command(.goLoop))
    let request = PlaybackRequest(id: PlaybackID(1), item: .L, mode: .primary, slide: 1, loops: true)
    #expect(Array(reveal.effects.prefix(4)) == [
        .showCurtain(.asSeen), .start(request), .startTimer(.transition(PlaybackID(1)), seconds: 10), .setCover(.none),
    ])

    var last = Column.L.state
    while last.playback?.mode != .safeMode { last = last.failed() }
    let hide = last.step(.player(last.currentID, .failed(reason: "boom")))
    #expect(hide.state.content == .empty)
    #expect(hide.effects.first == .setCover(.black))
}

// MARK: - End guard

/// Column P with a hand-built open guard, which no press opens away from the end.
private func guarded(token: UInt64) -> ShowState {
    var state = Column.P.state
    var playback = state.playback!
    playback.endGuard = token
    state.content = .showing(playback)
    return state
}

@Test func guardClearedOnLeave() {
    let before = guarded(token: 7)
    let step = before.step(.command(.goLoop))
    let request = PlaybackRequest(id: PlaybackID(3), item: .L, mode: .primary, slide: 1, loops: true)
    let log = LogEntry(event: .command(.goLoop), from: .presenting, to: .transitioning, outcome: .handled)
    #expect(step.effects == [
        .showCurtain(.asSeen), .cancelTimer(.endGuard(7)), .stop(PlaybackID(2)),
        .start(request), .startTimer(.transition(PlaybackID(3)), seconds: 10), .persist, .log(log),
    ])
    #expect(step.state.lastPresented == ResumePoint(item: .A, slide: 4))
}

@Test(arguments: [("current token clears it", 7, true), ("old token is stale", 6, false)] as [(String, UInt64, Bool)])
func guardTimer(name: String, token: UInt64, clears: Bool) {
    let before = guarded(token: 7)
    let event = ShowEvent.timerFired(.endGuard(token))
    let step = before.step(event)
    let outcome = clears ? Outcome.handled : .ignored(.stale)
    let log = ShowEffect.log(LogEntry(event: event, from: .presenting, to: .presenting, outcome: outcome))
    #expect(step.state == (clears ? Column.P.state : before), "\(name)")
    #expect(step.effects == (clears ? [.persist, log] : [log]), "\(name)")
}

// MARK: - Every step

private let allEvents: [TableEvent] = [
    .input(.next), .input(.previous), .input(.black), .command("freeze", .freeze),
    .command("confirmEnd", .confirmEnd), .command("dismissResume", .dismissResume),
    .command("goLoop", .goLoop), .command("goSituational", .goSituational),
    .command("goNextInQueue", .goNextInQueue), .command("goItem(A)", .goItem(Item.A.id)),
    .command("goItem(unknown)", .goItem(unknownID)), .command("returnTo(A,7)", .returnTo(Item.A.id, slide: 7)),
    .started, .positionChanged, .ended, .failed, .staleFailed, .transitionTimeout, .guardTimeout,
    .edit("showEdited(same show)", .fixture), .edit("showEdited(empty show)", Show()),
]

extension TableEvent: CustomTestStringConvertible {
    var testDescription: String { name }
}

@Test(arguments: Column.allCases, allEvents)
func everyStepLogsOnce(column: Column, tableEvent: TableEvent) {
    let before = column.state
    let event = tableEvent.event(in: column)
    let step = before.step(event)
    let logs = step.effects.filter { if case .log = $0 { true } else { false } }
    let expected = ShowEffect.log(LogEntry(event: event, from: before.phase, to: step.state.phase, outcome: step.outcome))
    #expect(logs == [expected])
    #expect(step.effects.last == expected)
}

@Test(arguments: Column.allCases, allEvents)
func persistOnlyWhenChanged(column: Column, tableEvent: TableEvent) {
    let before = column.state
    let step = before.step(tableEvent.event(in: column))
    let changed = step.state != before
    #expect(step.effects.filter { $0 == .persist }.count == (changed ? 1 : 0))
    if changed { #expect(step.effects.dropLast().last == .persist) }
}
