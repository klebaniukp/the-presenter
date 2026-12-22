import Testing
@testable import PresenterCore

// The table rows for next, previous, black and freeze are `inputs` in TransitionTests.swift.

private func log(_ event: ShowEvent, _ before: ShowState, to phase: ShowPhase) -> ShowEffect {
    .log(LogEntry(event: event, from: before.phase, to: phase, outcome: .handled))
}

@Test(arguments: [
    ("black over a deck", Column.P.state, ShowEvent.input(.black), Cover.black),
    ("black over a frozen deck", Column.FP.state, .input(.black), .black),
    ("freeze over a loop", Column.L.state, .command(.freeze), .frozen),
])
func coverFirstWhenHiding(name: String, before: ShowState, event: ShowEvent, cover: Cover) {
    let step = before.step(event)
    let phase: ShowPhase = cover == .black ? .black : .frozen
    #expect(step.effects == [.setCover(cover), .persist, log(event, before, to: phase)], "\(name)")
    #expect(step.state.content == before.content, "\(name)")
}

private let loopStart: [ShowEffect] = [
    .showCurtain(.asSeen), .stop(PlaybackID(2)),
    .start(PlaybackRequest(id: PlaybackID(3), item: .L, mode: .primary, slide: 1, loops: true)),
    .startTimer(.transition(PlaybackID(3)), seconds: 10),
]

@Test(arguments: [
    ("black again", Column.BP.state, ShowEvent.input(.black), [ShowEffect](), ShowPhase.presenting),
    ("next under black", Column.BP.state, .input(.next), [], .presenting),
    ("previous under black", Column.BP.state, .input(.previous), [], .presenting),
    ("freeze again", Column.FP.state, .command(.freeze), [], .presenting),
    ("go to another item under black", Column.BP.state, .command(.goLoop), loopStart, .transitioning),
    ("go to a slide under freeze", Column.FP.state, .command(.returnTo(Item.A.id, slide: 7)),
     [.send(PlaybackID(2), .goTo(slide: 7))], .presenting),
])
func coverLastWhenRevealing(name: String, before: ShowState, event: ShowEvent, first: [ShowEffect], phase: ShowPhase) {
    let step = before.step(event)
    #expect(step.effects == first + [.setCover(.none), .persist, log(event, before, to: phase)], "\(name)")
    #expect(step.state.cover == Cover.none, "\(name)")
}
