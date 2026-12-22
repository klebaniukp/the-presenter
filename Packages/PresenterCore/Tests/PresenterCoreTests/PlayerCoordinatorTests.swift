import Testing
@testable import PresenterCore

/// The calls made on the fakes, in order.
@MainActor private final class Journal {
    var calls: [String] = []
}

@MainActor private final class FakePlayer: Player {
    let name: String
    private let journal: Journal
    var isMuted = false
    private(set) var mutedAtStart: Bool?
    private(set) var preloadReturned = false
    private var gate: CheckedContinuation<PlayerError?, Never>?
    private var isStopped = false
    private var events: PlayerEventSink?
    let slideCount: Int? = nil
    let position: Position? = nil
    let mediaTime: MediaTime? = nil

    init(name: String, journal: Journal) { self.name = name; self.journal = journal }

    /// Stays open until `finishPreload` or `stop`.
    func preload() async throws(PlayerError) {
        journal.calls.append("preload \(name)")
        defer { preloadReturned = true }
        // A stopped player fails with its own error, so nothing may rely on it being `.stopped`.
        let error = isStopped ? .unreadable : await withCheckedContinuation { gate = $0 }
        if let error { throw error }
    }

    func finishPreload(_ error: PlayerError? = nil) {
        gate?.resume(returning: error)
        gate = nil
    }

    func start(at slide: Int, loops: Bool, events: @escaping PlayerEventSink) {
        journal.calls.append("start \(name) \(slide)\(loops ? " loops" : "")")
        mutedAtStart = isMuted
        self.events = events
    }

    /// Also after `stop`, as a late callback would.
    func send(_ event: PlayerEvent) { events?(event) }

    func next() { journal.calls.append("next \(name)") }
    func previous() { journal.calls.append("previous \(name)") }
    func goTo(slide: Int) { journal.calls.append("goTo \(name) \(slide)") }

    func stop() {
        journal.calls.append("stop \(name)")
        isStopped = true
        finishPreload(.unreadable)
    }

    func notes(for slide: Int) async -> String? { nil }
}

@MainActor private final class FakeFactory: PlayerFactory {
    private let journal: Journal
    /// Set: no player is made, for this reason.
    var refusal: PlayerError?
    private(set) var players: [FakePlayer] = []
    private var made: [String: Int] = [:]

    init(journal: Journal) { self.journal = journal }

    func makePlayer(for item: Item, mode: PlaybackMode) throws(PlayerError) -> any Player {
        journal.calls.append("make \(item.title) \(mode.rawValue)")
        if let refusal { throw refusal }
        made[item.title, default: 0] += 1
        let player = FakePlayer(name: "\(item.title)\(made[item.title]!)", journal: journal)
        players.append(player)
        return player
    }
}

@MainActor private final class FakeOutput: StageOutput {
    private let journal: Journal
    private(set) var effects: [ShowEffect] = []

    init(journal: Journal) { self.journal = journal }

    func attach(_ player: any Player, as id: PlaybackID) {
        journal.calls.append("attach \((player as? FakePlayer)?.name ?? "?") \(id.rawValue)")
    }

    func detach(_ id: PlaybackID) { journal.calls.append("detach \(id.rawValue)") }

    func handle(_ effect: ShowEffect, state: ShowState) {
        effects.append(effect)
        switch effect {
        case .showCurtain: journal.calls.append("curtain")
        case .hideCurtain: journal.calls.append("hideCurtain")
        case .setCover(let cover): journal.calls.append("cover \(cover.rawValue)")
        default: break
        }
    }

    var loggedEvents: [ShowEvent] { effects.compactMap { if case .log(let entry) = $0 { entry.event } else { nil } } }
    var notices: [OperatorNotice] { effects.compactMap { if case .notify(let notice) = $0 { notice } else { nil } } }
}

/// Timers run out only on `wake`, and ignore cancellation, so the coordinator has to check it itself.
@MainActor private final class ManualSleep {
    private(set) var requested: [Double] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var pending: Int { waiting.count }

    func sleep(_ seconds: Double) async {
        requested.append(seconds)
        await withCheckedContinuation { waiting.append($0) }
    }

    func wake() {
        let all = waiting
        waiting = []
        for continuation in all { continuation.resume() }
    }
}

/// Records the events the coordinator sends, when a test drives the coordinator by hand.
private final class Probe: ShowEffectHandler {
    var sent: [ShowEvent] = []
    func handle(_ effect: ShowEffect, state: ShowState) {
        if case .log(let entry) = effect { sent.append(entry.event) }
    }
}

@MainActor private final class Rig {
    let journal = Journal()
    let factory: FakeFactory
    let output: FakeOutput
    let sleeper = ManualSleep()
    let probe = Probe()
    var coordinator: PlayerCoordinator?
    private(set) var controller: ShowController
    private var sentinels: UInt64 = 1000

    /// With a `show`, the real controller drives the coordinator; without one, the test does and `probe` listens.
    init(show: Show? = nil) {
        factory = FakeFactory(journal: journal)
        output = FakeOutput(journal: journal)
        let coordinator = PlayerCoordinator(factory: factory, output: output,
                                            sleep: { [sleeper] seconds in await sleeper.sleep(seconds) })
        controller = if let show {
            ShowController(state: ShowState(show: show), handler: coordinator)
        } else {
            ShowController(state: ShowState(show: .fixture), handler: probe)
        }
        coordinator.controller = controller
        self.coordinator = coordinator
    }

    func handle(_ effect: ShowEffect, state: ShowState = Column.P.state) { coordinator?.handle(effect, state: state) }

    func start(_ item: Item, id: UInt64 = 1, mode: PlaybackMode = .primary, slide: Int = 1, loops: Bool = false,
               state: ShowState = Column.P.state) {
        let request = PlaybackRequest(id: PlaybackID(id), item: item, mode: mode, slide: slide, loops: loops)
        handle(.start(request), state: state)
    }

    /// Preloads and waits until the player's `preload` is running.
    func preload(_ item: Item) async -> FakePlayer {
        handle(.preload(item))
        let player = factory.players.last!
        await eventually { self.journal.calls.contains("preload \(player.name)") }
        return player
    }

    /// Runs a further timer to its end, so that every task woken before it has had its turn.
    func settle(sent: () -> [ShowEvent]) async {
        for _ in 0..<3 {
            sentinels += 1
            let id = TimerID.endGuard(sentinels)
            let pending = sleeper.pending
            handle(.startTimer(id, seconds: 1))
            await eventually { self.sleeper.pending > pending }
            sleeper.wake()
            await eventually { sent().contains(.timerFired(id)) }
        }
    }

    /// The timer events among `events`, without those of `settle`.
    func fired(_ events: [ShowEvent]) -> [TimerID] {
        events.compactMap {
            if case .timerFired(let id) = $0 {
                if case .endGuard(let token) = id, token > 1000 { nil } else { id }
            } else {
                nil
            }
        }
    }
}

/// Yields until `condition` holds. Fails after 5 s instead of hanging.
@MainActor private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("condition not met in time", sourceLocation: sourceLocation)
            return
        }
        await Task.yield()
    }
}

// MARK: Start, stop, commands

@MainActor @Test func attachBeforeStart() {
    let rig = Rig()
    rig.start(.A, id: 7, slide: 3)
    rig.start(.L, id: 8, loops: true) // without a `stop` first: the old player still goes
    #expect(rig.journal.calls == [
        "make A primary", "attach A1 7", "start A1 3",
        "stop A1", "detach 7", "make L primary", "attach L1 8", "start L1 1 loops",
    ])
}

@MainActor @Test func stopThenDetach() {
    let rig = Rig()
    rig.start(.A, id: 7)
    rig.journal.calls = []
    rig.handle(.stop(PlaybackID(8)))
    #expect(rig.journal.calls == [])
    rig.handle(.stop(PlaybackID(7)))
    rig.handle(.stop(PlaybackID(7)))
    #expect(rig.journal.calls == ["stop A1", "detach 7"])
}

@MainActor @Test(arguments: [
    (PlayerCommand.next, "next A1"), (.previous, "previous A1"), (.goTo(slide: 4), "goTo A1 4"),
])
func commandsReachOnlyTheCurrentPlayer(command: PlayerCommand, call: String) {
    let rig = Rig()
    rig.handle(.send(PlaybackID(1), command)) // nothing on yet
    rig.start(.A, id: 1)
    rig.journal.calls = []
    rig.handle(.send(PlaybackID(2), command))
    #expect(rig.journal.calls == [])
    rig.handle(.send(PlaybackID(1), command))
    #expect(rig.journal.calls == [call])
}

// MARK: Events

enum Leaving: CaseIterable, Sendable { case stopped, replaced, stoppedAndReplaced }

private let playerEvents: [PlayerEvent] = [
    .started(Position(slide: 1, count: 10)), .positionChanged(Position(slide: 2, count: 10)), .ended,
    .failed(reason: "boom"),
]

@MainActor @Test(arguments: playerEvents, Leaving.allCases)
func lateEventsAreDropped(event: PlayerEvent, leaving: Leaving) {
    let rig = Rig()
    rig.start(.A, id: 1)
    let old = rig.factory.players[0]
    old.send(event)
    #expect(rig.probe.sent == [.player(PlaybackID(1), event)])
    rig.probe.sent = []

    if leaving != .replaced { rig.handle(.stop(PlaybackID(1))) }
    if leaving != .stopped { rig.start(.B, id: 2) }
    old.send(event)
    #expect(rig.probe.sent == [])

    if leaving != .stopped {
        rig.factory.players[1].send(event)
        #expect(rig.probe.sent == [.player(PlaybackID(2), event)])
    }
}

// MARK: Preload

enum Harmless: CaseIterable, Sendable { case unchanged, title, endPolicy, safeAssets }

@MainActor @Test(arguments: Harmless.allCases)
func matchingPreloadIsReused(edit: Harmless) async {
    let rig = Rig()
    let player = await rig.preload(.C)
    player.finishPreload()
    rig.handle(.cancelPreload(Item.A.id)) // another item's: kept
    var item = Item.C
    switch edit {
    case .unchanged: break
    case .title: item.title = "new title"
    case .endPolicy: item.endPolicy = .hold
    case .safeAssets: item = item.newSafe
    }
    rig.start(item)
    #expect(rig.journal.calls == ["make C primary", "preload C1", "attach C1 1", "start C1 1"])
    // It is on stage now: a late `cancelPreload` leaves it alone.
    rig.handle(.cancelPreload(item.id))
    #expect(rig.journal.calls.last == "start C1 1")
}

enum Unusable: CaseIterable, Sendable { case safeMode, path, kind, pdfNotes }

@MainActor @Test(arguments: Unusable.allCases)
func unusablePreloadIsStopped(why: Unusable) async {
    let rig = Rig()
    _ = await rig.preload(.C)
    var item = Item.C
    var mode = PlaybackMode.primary
    switch why {
    case .safeMode: mode = .safeMode
    case .path: item.libraryPath = "items/replaced"
    case .kind: item.kind = .images
    case .pdfNotes: item.pdfNotes = .right
    }
    rig.start(item, mode: mode)
    #expect(rig.journal.calls == [
        "make C primary", "preload C1", "stop C1", "make C \(mode.rawValue)", "attach C2 1", "start C2 1",
    ])
}

@MainActor @Test func preloadOfAnotherItemSurvivesAStart() async {
    let rig = Rig()
    _ = await rig.preload(.B)
    rig.start(.A)
    rig.start(.B, id: 2)
    #expect(rig.journal.calls == [
        "make B primary", "preload B1", "make A primary", "attach A1 1", "start A1 1",
        "stop A1", "detach 1", "attach B1 2", "start B1 1",
    ])
}

@MainActor @Test func newPreloadStopsTheOld() async {
    let rig = Rig()
    _ = await rig.preload(.A)
    _ = await rig.preload(.B)
    rig.handle(.cancelPreload(Item.B.id))
    rig.start(.B)
    #expect(rig.journal.calls == [
        "make A primary", "preload A1", "stop A1", "make B primary", "preload B1", "stop B1",
        "make B primary", "attach B2 1", "start B2 1",
    ])
}

@MainActor @Test func preloadFailureIsReportedOnce() async {
    let rig = Rig()
    let player = await rig.preload(.A)
    player.finishPreload(.passwordProtected)
    await eventually { !rig.probe.sent.isEmpty }
    rig.handle(.cancelPreload(Item.A.id))
    await rig.settle { rig.probe.sent }
    let failures = rig.probe.sent.filter { if case .preloadFailed = $0 { true } else { false } }
    #expect(failures == [.preloadFailed(Item.A.id, reason: "file needs a password")])
    #expect(rig.journal.calls == ["make A primary", "preload A1", "stop A1"])
    rig.start(.A) // a fresh player tries again
    #expect(rig.journal.calls.suffix(3) == ["make A primary", "attach A2 1", "start A2 1"])
}

enum Dropping: CaseIterable, Sendable { case cancelled, replaced, replacedBySameItem, startedInSafeMode }

@MainActor @Test(arguments: Dropping.allCases, [true, false])
func droppedPreloadReportsNothing(how: Dropping, wasRunning: Bool) async {
    let rig = Rig()
    let player: FakePlayer
    if wasRunning {
        player = await rig.preload(.A)
    } else {
        rig.handle(.preload(.A)) // dropped before its task has had a turn
        player = rig.factory.players[0]
    }
    switch how {
    case .cancelled: rig.handle(.cancelPreload(Item.A.id))
    case .replaced: rig.handle(.preload(.B))
    case .replacedBySameItem: rig.handle(.preload(.A))
    case .startedInSafeMode: rig.start(.A, mode: .safeMode)
    }
    await eventually { player.preloadReturned }
    #expect(rig.probe.sent == [])
    // The failure of the dropped one did not take its successor with it.
    if how == .replacedBySameItem {
        rig.start(.A)
        #expect(rig.journal.calls.suffix(2) == ["attach A2 1", "start A2 1"])
    }
}

@MainActor @Test(arguments: [nil, PlayerError.unreadable], [true, false])
func startDuringARunningPreload(error: PlayerError?, wasRunning: Bool) async {
    let rig = Rig()
    let player: FakePlayer
    if wasRunning {
        player = await rig.preload(.A)
        rig.start(.A)
    } else {
        rig.handle(.preload(.A))
        rig.start(.A) // taken before the preload task has had a turn
        player = rig.factory.players[0]
        await eventually { rig.journal.calls.contains("preload A1") }
    }
    player.finishPreload(error)
    await eventually { player.preloadReturned }
    #expect(rig.probe.sent == []) // `start` reports its own failure
    #expect(rig.factory.players.count == 1)
    #expect(!rig.journal.calls.contains("stop A1"))
    player.send(.started(Position(slide: 1)))
    #expect(rig.probe.sent == [.player(PlaybackID(1), .started(Position(slide: 1)))])
}

/// B on stage and C waiting, then speaker notes are marked on C. The journal starts at that edit.
@MainActor private func notesMarkedWhileWaiting() async -> Rig {
    let rig = Rig(show: .fixture)
    rig.controller.send(.command(.goItem(Item.B.id)))
    rig.factory.players[0].send(.started(Position(slide: 1, count: 10)))
    await eventually { rig.journal.calls.contains("preload C1") }
    rig.factory.players[1].finishPreload()
    rig.journal.calls = []
    rig.controller.send(.showEdited(Show.fixture.replacing(.C.noted)))
    await eventually { rig.journal.calls.contains("preload C2") }
    return rig
}

@MainActor @Test func editedItemIsPreparedAgainAndThenUsed() async {
    let rig = await notesMarkedWhileWaiting()
    #expect(rig.journal.calls == ["stop C1", "make C primary", "preload C2"])
    rig.factory.players[2].finishPreload()
    rig.journal.calls = []
    rig.controller.send(.command(.goItem(Item.C.id)))
    #expect(rig.journal.calls == ["curtain", "stop B1", "detach 1", "attach C2 2", "start C2 1"])
}

/// The old version is not kept as a backup: the operator is told once, and the start tries the new one cold.
@MainActor @Test func editedItemThatWillNotOpen() async {
    let rig = await notesMarkedWhileWaiting()
    rig.factory.players[2].finishPreload(.unreadable)
    await eventually { !rig.output.notices.isEmpty }
    #expect(rig.journal.calls == ["stop C1", "make C primary", "preload C2", "stop C2"])
    #expect(rig.output.notices == [.preloadFailed(Item.C.id, reason: "file cannot be read")])
    rig.journal.calls = []
    rig.controller.send(.command(.goItem(Item.C.id)))
    #expect(rig.journal.calls == ["curtain", "stop B1", "detach 1", "make C primary", "attach C3 2", "start C3 1"])
    #expect(rig.output.notices.count == 1)
}

/// The old player is off before the new one is made, and nothing it still says is sent on.
@MainActor @Test func editedItemStartsAgainWhileStarting() async {
    let rig = Rig(show: .fixture)
    rig.controller.send(.command(.goItem(Item.A.id)))
    rig.journal.calls = []
    rig.controller.send(.showEdited(Show.fixture.replacing(.A.moved)))
    #expect(rig.journal.calls == ["curtain", "stop A1", "detach 1", "make A primary", "attach A2 2", "start A2 1"])

    let events = rig.output.loggedEvents
    for event in playerEvents { rig.factory.players[0].send(event) }
    #expect(rig.output.loggedEvents == events)

    rig.journal.calls = []
    rig.factory.players[1].send(.started(Position(slide: 1, count: 10)))
    #expect(rig.journal.calls.first == "hideCurtain")
    #expect(rig.controller.state.phase == .presenting)

    // Both start timers were cancelled.
    await eventually { rig.sleeper.pending == 2 }
    rig.sleeper.wake()
    await rig.settle { rig.output.loggedEvents }
    #expect(rig.fired(rig.output.loggedEvents) == [])
}

@MainActor @Test func editedItemOnStageIsNotTouched() async {
    let rig = Rig(show: .fixture)
    rig.controller.send(.command(.goItem(Item.A.id)))
    rig.factory.players[0].send(.started(Position(slide: 1, count: 10)))
    await eventually { rig.journal.calls.contains("preload B1") }
    rig.journal.calls = []
    rig.controller.send(.showEdited(Show.fixture.replacing(.A.moved)))
    #expect(rig.journal.calls == [])
    #expect(rig.controller.state.playback?.isOutdated == true)
}

// MARK: No player for the item

/// The factory's own reason reaches the core.
@MainActor @Test(arguments: [PlayerError.unsupported, .fileMissing])
func noPlayerForAStartOrAPreload(refusal: PlayerError) async {
    let rig = Rig()
    _ = await rig.preload(.B)
    rig.factory.refusal = refusal
    rig.start(.A, id: 3)
    #expect(rig.probe.sent == [.player(PlaybackID(3), .failed(reason: refusal.reason))])
    rig.probe.sent = []
    rig.handle(.preload(.C))
    #expect(rig.probe.sent == [.preloadFailed(Item.C.id, reason: refusal.reason)])
    #expect(rig.journal.calls == ["make B primary", "preload B1", "make A primary", "stop B1", "make C primary"])
}

/// Every failure is sent from inside the effect that caused it.
@MainActor @Test func noPlayerGoesDownTheFailureLadder() async {
    let rig = Rig(show: .fixture)
    rig.factory.refusal = .unsupported
    rig.controller.send(.command(.goItem(Item.A.id)))

    #expect(rig.journal.calls.filter { $0.hasPrefix("make") } == [
        "make A primary", "make A safeMode", "make S primary", "make S safeMode", "make L primary",
        "make L safeMode",
    ])
    #expect(!rig.journal.calls.contains { $0.hasPrefix("attach") || $0.hasPrefix("detach") })
    #expect(rig.controller.state.content == .empty)
    #expect(rig.controller.state.phase == .black)
    #expect(rig.output.loggedEvents == [.command(.goItem(Item.A.id))]
            + (1...6).map { .player(PlaybackID($0), .failed(reason: "format not supported")) })
    #expect(rig.output.notices.count == 6)

    // All six transition timers were cancelled.
    await eventually { rig.sleeper.pending == 6 }
    rig.sleeper.wake()
    await rig.settle { rig.output.loggedEvents }
    #expect(rig.fired(rig.output.loggedEvents) == [])
}

// MARK: Timers

@MainActor @Test func timersFireOnce() async {
    let rig = Rig()
    rig.handle(.startTimer(.endGuard(1), seconds: 3))
    rig.handle(.startTimer(.transition(PlaybackID(1)), seconds: 10))
    await eventually { rig.sleeper.pending == 2 }
    #expect(rig.sleeper.requested.sorted() == [3, 10])
    #expect(rig.probe.sent == [])
    rig.sleeper.wake()
    await rig.settle { rig.probe.sent }
    let fired = rig.fired(rig.probe.sent)
    #expect(fired.count == 2)
    #expect(Set(fired) == [.endGuard(1), .transition(PlaybackID(1))])
}

@MainActor @Test func cancelledTimersNeverFire() async {
    let rig = Rig()
    rig.handle(.startTimer(.endGuard(1), seconds: 3))
    rig.handle(.startTimer(.transition(PlaybackID(1)), seconds: 10))
    rig.handle(.cancelTimer(.endGuard(1)))
    rig.handle(.cancelTimer(.transition(PlaybackID(1))))
    rig.handle(.cancelTimer(.endGuard(2))) // never started
    await eventually { rig.sleeper.pending == 2 }
    rig.sleeper.wake()
    await rig.settle { rig.probe.sent }
    #expect(rig.fired(rig.probe.sent) == [])
}

@MainActor @Test func restartedTimerFiresOnce() async {
    let rig = Rig()
    rig.handle(.startTimer(.endGuard(1), seconds: 3))
    rig.handle(.startTimer(.endGuard(1), seconds: 4))
    await eventually { rig.sleeper.pending == 2 }
    rig.sleeper.wake()
    await rig.settle { rig.probe.sent }
    #expect(rig.fired(rig.probe.sent) == [.endGuard(1)])
}

@MainActor @Test func realSleepFiresAndCancels() async {
    let journal = Journal()
    let output = FakeOutput(journal: journal)
    let coordinator = PlayerCoordinator(factory: FakeFactory(journal: journal), output: output)
    let probe = Probe()
    let controller = ShowController(state: ShowState(show: .fixture), handler: probe)
    coordinator.controller = controller
    coordinator.handle(.startTimer(.endGuard(1), seconds: 0.01), state: controller.state)
    coordinator.handle(.cancelTimer(.endGuard(1)), state: controller.state)
    coordinator.handle(.startTimer(.endGuard(2), seconds: 0.05), state: controller.state)
    await eventually { !probe.sent.isEmpty }
    #expect(probe.sent == [.timerFired(.endGuard(2))])
}

// MARK: Sound

@MainActor @Test(arguments: [
    (Column.P, false), (.T, false), (.BP, true), (.BT, true), (.FP, true),
])
func startFollowsTheCover(column: Column, muted: Bool) async {
    let rig = Rig()
    rig.start(.A, state: column.state)
    #expect(rig.factory.players[0].mutedAtStart == muted)
    let preloaded = await rig.preload(.B)
    rig.start(.B, id: 2, state: column.state)
    #expect(preloaded.mutedAtStart == muted)
}

@MainActor @Test func muteFollowsTheCover() {
    let rig = Rig()
    rig.handle(.setCover(.black)) // nothing on stage
    rig.start(.A)
    let player = rig.factory.players[0]
    for (cover, muted) in [(Cover.black, true), (.none, false), (.frozen, true), (.none, false)] {
        rig.handle(.setCover(cover))
        #expect(player.isMuted == muted, "\(cover)")
    }
    #expect(rig.output.effects == [.setCover(.black), .setCover(.black), .setCover(.none), .setCover(.frozen),
                                   .setCover(.none)])
}

/// A deck failing under black is replaced by its safe mode, which must not be heard either.
@MainActor @Test func playerStartedUnderBlackIsMuted() {
    let rig = Rig(show: .fixture)
    rig.controller.send(.command(.goItem(Item.A.id)))
    rig.factory.players[0].send(.started(Position(slide: 1, count: 10)))
    rig.controller.send(.input(.black))
    rig.factory.players[0].send(.failed(reason: "boom"))
    let safe = rig.factory.players.last!
    #expect(safe.name == "A2")
    #expect(safe.mutedAtStart == true)
    safe.send(.started(Position(slide: 1, count: 10)))
    rig.controller.send(.input(.black))
    #expect(!safe.isMuted)
}

// MARK: Everything else

@MainActor @Test(arguments: [
    .showCurtain(.asSeen), .hideCurtain, .notify(.noLoop), .persist,
    .log(LogEntry(event: .input(.next), from: .loop, to: .loop, outcome: .handled)),
] as [ShowEffect])
func otherEffectsGoToTheOutput(effect: ShowEffect) {
    let rig = Rig()
    rig.handle(effect)
    #expect(rig.output.effects == [effect])
    #expect(rig.factory.players.isEmpty)
}

/// Players, timers and preload tasks do not keep the coordinator alive, and nothing is sent once it is gone.
@MainActor @Test func releasedCoordinatorIsSilent() async {
    let rig = Rig()
    rig.start(.A)
    let preloading = await rig.preload(.B)
    rig.handle(.startTimer(.endGuard(1), seconds: 3))
    await eventually { rig.sleeper.pending == 1 }
    weak let released = rig.coordinator
    rig.coordinator = nil
    #expect(released == nil)
    rig.factory.players[0].send(.ended)
    preloading.finishPreload(.unreadable)
    rig.sleeper.wake()
    await eventually { preloading.preloadReturned }
    #expect(rig.probe.sent == [])
}

// MARK: End to end

@MainActor @Test func loopToDeckToEndToFallback() async {
    let rig = Rig(show: Show(loop: .L, situational: .S, isSituationalArmed: true, queue: [.A]))
    let journal = rig.journal

    rig.controller.send(.command(.goLoop))
    let loop = rig.factory.players[0]
    loop.send(.started(Position(slide: 1, count: 1)))
    await eventually { journal.calls.contains("preload A1") }
    let deck = rig.factory.players[1]
    deck.finishPreload()

    rig.controller.send(.command(.goNextInQueue))
    deck.send(.started(Position(slide: 1, count: 2)))
    await eventually { journal.calls.contains("preload S1") }
    let fallback = rig.factory.players[2]
    fallback.finishPreload()

    rig.controller.send(.input(.next))
    deck.send(.positionChanged(Position(slide: 2, count: 2, isAtEnd: true)))
    rig.controller.send(.input(.next)) // opens the end guard
    rig.controller.send(.input(.next))
    fallback.send(.started(Position(slide: 1, count: 3)))

    #expect(journal.calls == [
        "curtain", "make L primary", "attach L1 1", "start L1 1 loops", "cover none",
        "hideCurtain", "make A primary", "preload A1",
        "curtain", "stop L1", "detach 1", "attach A1 2", "start A1 1",
        "hideCurtain", "make S primary", "preload S1",
        "next A1",
        "curtain", "stop A1", "detach 2", "attach S1 4", "start S1 1 loops",
        "hideCurtain",
    ])
    #expect(rig.controller.state.phase == .situational)
    #expect(rig.output.notices == [])

    // Three transition timers and the end guard, all cancelled.
    await eventually { rig.sleeper.pending == 4 }
    rig.sleeper.wake()
    await rig.settle { rig.output.loggedEvents }
    #expect(rig.fired(rig.output.loggedEvents) == [])
}
