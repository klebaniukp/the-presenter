import Testing
@testable import PresenterCore

private func playback(_ source: ContentSource, _ item: Item) -> Playback {
    Playback(id: PlaybackID(1), source: source, item: item, mode: .primary, position: Position(slide: 1))
}

private let transitioning = Content.transitioning(Transition(from: .loop, to: playback(.item, .A)))
private let loop = Content.showing(playback(.loop, .L))
private let situational = Content.showing(playback(.situational, .S))
private let item = Content.showing(playback(.item, .A))

@Test(arguments: [
    ("none, empty", Cover.none, Content.empty, ShowPhase.black),
    ("none, transitioning", .none, transitioning, .transitioning),
    ("none, loop", .none, loop, .loop),
    ("none, situational", .none, situational, .situational),
    ("none, item", .none, item, .presenting),
    ("black, empty", .black, .empty, .black),
    ("black, transitioning", .black, transitioning, .black),
    ("black, loop", .black, loop, .black),
    ("black, situational", .black, situational, .black),
    ("black, item", .black, item, .black),
    ("frozen, empty", .frozen, .empty, .black),
    ("frozen, transitioning", .frozen, transitioning, .frozen),
    ("frozen, loop", .frozen, loop, .frozen),
    ("frozen, situational", .frozen, situational, .frozen),
    ("frozen, item", .frozen, item, .frozen),
])
func phase(name: String, cover: Cover, content: Content, expected: ShowPhase) {
    var state = ShowState(show: .fixture)
    state.cover = cover
    state.content = content
    #expect(state.phase == expected, "\(name)")
}

@Test(arguments: [
    ("empty", Content.empty, nil),
    ("transitioning", transitioning, playback(.item, .A)),
    ("showing", loop, playback(.loop, .L)),
])
func currentPlayback(name: String, content: Content, expected: Playback?) {
    var state = ShowState(show: .fixture)
    state.content = content
    #expect(state.playback == expected, "\(name)")
}

@Test func initNormalizesShow() {
    let state = ShowState(show: Show(queue: [.A, .B, .A]))
    #expect(state.show == Show(queue: [.A, .B]))
}
