import Testing
@testable import PresenterCore

/// One rung: what the ladder starts after the previous one failed.
struct Rung: Sendable {
    let source: ContentSource
    let item: Item
    let mode: PlaybackMode
    let slide: Int
}

struct LadderCase: Sendable, CustomTestStringConvertible {
    let name: String
    let show: Show
    var byTimeout = false
    let rungs: [Rung] // after the last one fails, the stage is empty
    var testDescription: String { name }

    var reason: String { byTimeout ? "timed out" : "boom" }

    /// A at slide 4: on stage, or still starting when the failures are to be timeouts.
    var start: ShowState {
        let fresh = ShowState(show: show)
        if byTimeout { return fresh.after(.command(.returnTo(Item.A.id, slide: 4))) }
        return fresh.after(.command(.goItem(Item.A.id))).started().positionChanged(4)
    }
}

private func withoutSafeMode(_ item: Item) -> Item {
    var copy = item
    copy.safeMode = nil
    return copy
}

private let bare = Show(loop: withoutSafeMode(.L), situational: withoutSafeMode(.S), isSituationalArmed: true,
                        queue: [withoutSafeMode(.A), .B])
private let disarmed = Show(loop: .L, situational: .S, isSituationalArmed: false, queue: [.A, .B])
private let noSituational = Show(loop: .L, isSituationalArmed: true, queue: [.A, .B])
private let noLoop = Show(situational: .S, isSituationalArmed: true, queue: [.A, .B])

private let safeA = Rung(source: .item, item: .A, mode: .safeMode, slide: 4)
private let primaryS = Rung(source: .situational, item: .S, mode: .primary, slide: 1)
private let safeS = Rung(source: .situational, item: .S, mode: .safeMode, slide: 1)
private let primaryL = Rung(source: .loop, item: .L, mode: .primary, slide: 1)
private let safeL = Rung(source: .loop, item: .L, mode: .safeMode, slide: 1)

private let fullLadder = [safeA, primaryS, safeS, primaryL, safeL]

private let ladderCases = [
    LadderCase(name: "by failed", show: .fixture, rungs: fullLadder),
    LadderCase(name: "by timeout", show: .fixture, byTimeout: true, rungs: fullLadder),
    LadderCase(name: "without safe assets", show: bare, rungs: [
        Rung(source: .situational, item: withoutSafeMode(.S), mode: .primary, slide: 1),
        Rung(source: .loop, item: withoutSafeMode(.L), mode: .primary, slide: 1),
    ]),
    LadderCase(name: "disarmed", show: disarmed, rungs: [safeA, primaryL, safeL]),
    LadderCase(name: "no situational", show: noSituational, rungs: [safeA, primaryL, safeL]),
    LadderCase(name: "no loop", show: noLoop, rungs: [safeA, primaryS, safeS]),
]

@Test(arguments: ladderCases)
func ladder(testCase: LadderCase) {
    var state = testCase.start
    #expect(state.playback?.position.slide == 4)

    for index in 0...testCase.rungs.count {
        let before = state
        let old = before.playback!
        let event: ShowEvent = testCase.byTimeout
            ? .timerFired(.transition(old.id))
            : .player(old.id, .failed(reason: testCase.reason))
        let step = before.step(event)
        state = step.state

        let notice = ShowEffect.notify(.playbackFailed(old.item.id, old.mode, reason: testCase.reason))
        var teardown: [ShowEffect] = [.stop(old.id)]
        if case .transitioning = before.content { teardown.insert(.cancelTimer(.transition(old.id)), at: 0) }

        var effects: [ShowEffect]
        if index < testCase.rungs.count {
            let rung = testCase.rungs[index]
            let id = PlaybackID(old.id.rawValue + 1)
            let playback = Playback(id: id, source: rung.source, item: rung.item, mode: rung.mode,
                                    position: Position(slide: rung.slide),
                                    loaded: rung.item.playerInputs(for: rung.mode))
            let request = PlaybackRequest(id: id, item: rung.item, mode: rung.mode, slide: rung.slide,
                                          loops: rung.source != .item)
            // By timeout A was never seen, and its safe-mode start is still the same unseen start.
            let anchor = testCase.byTimeout && index == 0 ? nil : Item.A.id
            #expect(state.content == .transitioning(Transition(from: before.phase, to: playback, anchorBefore: anchor)),
                    "rung \(index)")
            #expect(state.phase == .transitioning, "rung \(index)")
            effects = [notice, .showCurtain(.asSeen)] + teardown
                + [.start(request), .startTimer(.transition(id), seconds: 10)]
        } else {
            #expect(state.content == .empty)
            #expect(state.phase == .black)
            effects = [.setCover(.black), notice] + teardown
            if testCase.show.loop == nil { effects.append(.notify(.noLoop)) }
        }
        effects += [.persist, .log(LogEntry(event: event, from: before.phase, to: state.phase, outcome: .handled))]
        #expect(step.effects == effects, "rung \(index)")
    }

    // The ladder never starts the next speaker by itself.
    #expect(state.queueAnchor == Item.A.id)
}

@Test(arguments: [("past the last image", 12, 10), ("within the images", 9, 9)])
func safeModeClampsSlide(name: String, slide: Int, expected: Int) {
    let primary = Column.P.state.positionChanged(slide)
    let step = primary.step(.player(primary.currentID, .failed(reason: "boom")))
    let request = PlaybackRequest(id: PlaybackID(3), item: .A, mode: .safeMode, slide: expected, loops: false)
    #expect(step.effects.contains(.start(request)), "\(name)")
    #expect(step.state.playback?.position.slide == expected, "\(name)")
}
