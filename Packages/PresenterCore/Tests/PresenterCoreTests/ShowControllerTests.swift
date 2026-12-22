import Testing
@testable import PresenterCore

private final class RecordingHandler: ShowEffectHandler {
    var effects: [ShowEffect] = []
    var states: [ShowState] = []
    /// Set to answer every `start` with a failure, as a broken player would.
    weak var failing: ShowController?
    /// Set to record the controller's own state next to the one each effect came with.
    weak var watched: ShowController?
    var watchedStates: [ShowState] = []
    /// Sent, all from inside the first `start`.
    var answers: [ShowEvent] = []
    private var depth = 0
    private(set) var deepest = 0

    func handle(_ effect: ShowEffect, state: ShowState) {
        depth += 1
        deepest = max(deepest, depth)
        defer { depth -= 1 }
        effects.append(effect)
        states.append(state)
        if let watched { watchedStates.append(watched.state) }
        if case .start(let request) = effect {
            failing?.send(.player(request.id, .failed(reason: "boom")))
            let events = answers
            answers = []
            for event in events { watched?.send(event) }
        }
    }
}

@Test func effectsInOrder() {
    let handler = RecordingHandler()
    var expected = ShowState(show: .fixture)
    let controller = ShowController(state: expected, handler: handler)
    handler.watched = controller
    let events: [ShowEvent] = [
        .command(.goItem(Item.A.id)), .player(PlaybackID(1), .started(Position(slide: 1, count: 10))), .input(.black),
    ]
    for event in events {
        let step = ShowReducer.reduce(expected, event)
        expected = step.state
        handler.effects = []
        handler.states = []
        handler.watchedStates = []
        controller.send(event)
        #expect(controller.state == expected, "\(event)")
        #expect(handler.effects == step.effects, "\(event)")
        #expect(handler.states == Array(repeating: step.state, count: step.effects.count), "\(event)")
        #expect(handler.watchedStates == handler.states, "\(event)")
    }
}

@Test func pendingEventsInTheOrderSent() {
    let handler = RecordingHandler()
    let controller = ShowController(state: ShowState(show: .fixture), handler: handler)
    let go = ShowEvent.command(.goItem(Item.A.id))
    handler.watched = controller
    handler.answers = [
        .player(PlaybackID(1), .started(Position(slide: 1, count: 10))),
        .player(PlaybackID(1), .positionChanged(Position(slide: 2, count: 10))),
        .input(.black),
    ]
    let sent = [go] + handler.answers
    controller.send(go)
    #expect(handler.effects.compactMap { if case .log(let entry) = $0 { entry.event } else { nil } } == sent)
    #expect(handler.watchedStates == handler.states)
    #expect(controller.state == sent.reduce(ShowState(show: .fixture)) { $0.after($1) })
}

@Test func reentrantSend() {
    let handler = RecordingHandler()
    let initial = ShowState(show: .fixture)
    let controller = ShowController(state: initial, handler: handler)
    handler.failing = controller
    let go = ShowEvent.command(.goItem(Item.A.id))
    controller.send(go)

    let starts = handler.effects.compactMap { if case .start(let request) = $0 { request } else { nil } }
    #expect(starts.map(\.id) == (1...6).map { PlaybackID($0) })
    #expect(starts.map(\.item) == [.A, .A, .S, .S, .L, .L])
    #expect(controller.state.content == .empty)
    #expect(controller.state.phase == .black)
    #expect(handler.deepest == 1)

    // Each failure is applied after all the effects of the event before it, in the order sent.
    let first = ShowReducer.reduce(initial, go).effects
    #expect(Array(handler.effects.prefix(first.count)) == first)
    let logged = handler.effects.compactMap { if case .log(let entry) = $0 { entry.event } else { nil } }
    #expect(logged == [go] + (1...6).map { .player(PlaybackID($0), .failed(reason: "boom")) })

    // The controller is not left draining.
    handler.failing = nil
    controller.send(.command(.goLoop))
    #expect(controller.state.playback?.item == .L)
}
