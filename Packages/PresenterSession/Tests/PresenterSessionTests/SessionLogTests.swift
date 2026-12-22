import Foundation
import PresenterCore
import Testing
@testable import PresenterSession

/// Collects what the controller says about each event.
private final class Entries: ShowEffectHandler {
    var all: [LogEntry] = []
    func handle(_ effect: ShowEffect, state: ShowState) {
        if case .log(let entry) = effect { all.append(entry) }
    }
}

private func secretItem() -> Item {
    Item(title: "SECRET title", kind: .pdf, source: SourceFile(originalPath: "/SECRET/original.pdf"),
         libraryPath: "SECRET/library.pdf", safeMode: SafeModeAssets(directory: "SECRET/safe", slideCount: 3),
         preflight: PreflightResult(status: .red, issues: ["SECRET issue"]))
}

@Test func noLineHoldsATitlePathOrReason() {
    let item = secretItem()
    let show = Show(loop: secretItem(), queue: [item])
    let id = item.id, playback = PlaybackID(41)
    let events: [(ShowEvent, String)] = [
        (.input(.next), "input next:"),
        (.input(.previous), "input previous:"),
        (.input(.black), "input black:"),
        (.command(.goLoop), "command goLoop:"),
        (.command(.goSituational), "command goSituational:"),
        (.command(.goNextInQueue), "command goNextInQueue:"),
        (.command(.goItem(id)), "command goItem item=\(id.rawValue):"),
        (.command(.returnTo(id, slide: 7)), "command returnTo item=\(id.rawValue) slide=7:"),
        (.command(.freeze), "command freeze:"),
        (.command(.confirmEnd), "command confirmEnd:"),
        (.player(playback, .started(Position(slide: 2))), "player playback=41 started slide=2:"),
        (.player(playback, .positionChanged(Position(slide: 3))), "player playback=41 positionChanged slide=3:"),
        (.player(playback, .ended), "player playback=41 ended:"),
        (.player(playback, .failed(reason: "SECRET reason")), "player playback=41 failed:"),
        (.timerFired(.transition(playback)), "timer transition playback=41:"),
        (.timerFired(.endGuard(9)), "timer endGuard token=9:"),
        (.showEdited(show), "edit:"),
        (.preloadFailed(id, reason: "SECRET reason"), "preloadFailed item=\(id.rawValue):"),
    ]
    let entries = Entries()
    let controller = ShowController(state: ShowState(show: show), handler: entries)
    for (event, _) in events { controller.send(event) }

    #expect(entries.all.map(\.event) == events.map(\.0))
    for (entry, (_, start)) in zip(entries.all, events) {
        let line = SessionLog.line(for: entry)
        #expect(line.hasPrefix(start), "\(line)")
        #expect(!line.contains("SECRET"), "\(line)")
    }
}

@Test func aLineTellsThePhasesAndTheOutcome() {
    let entries = Entries()
    let controller = ShowController(state: ShowState(show: Show(loop: secretItem())), handler: entries)
    controller.send(.command(.goLoop))
    controller.send(.input(.next))
    #expect(entries.all.map(SessionLog.line) == [
        "command goLoop: black -> transitioning, handled",
        "input next: transitioning -> transitioning, ignored(transitioning)",
    ])
}
