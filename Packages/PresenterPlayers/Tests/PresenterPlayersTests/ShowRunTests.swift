import CoreGraphics
import Foundation
import PresenterCore
import Testing
@testable import PresenterPlayers

// MARK: Helpers

/// The colours the decks of these tests are made of.
private let palette: [(name: String, pixel: Pixel)] = [
    ("black", .black), ("red", .red), ("green", .green), ("blue", .blue), ("white", .white),
    ("yellow", Pixel(red: 255, green: 255, blue: 0)), ("cyan", Pixel(red: 0, green: 255, blue: 255)),
    ("magenta", Pixel(red: 255, green: 0, blue: 255)), ("grey", Pixel(red: 128, green: 128, blue: 128)),
]

/// Stands for the output window: writes down what the show does, and keeps it silent. The coordinator owns
/// `isMuted`, so the mute is set again each time the coordinator has just written it.
@MainActor final class RecordingOutput: StageOutput {
    weak var controller: ShowController?
    /// "title mode type" for every player put on stage.
    private(set) var attached: [String] = []
    private(set) var detached: [String] = []
    /// "title: event", with the colour of a page that is on the player's view.
    private(set) var reported: [String] = []
    private(set) var notices: [OperatorNotice] = []
    private(set) var players: [any Player] = []
    private var titles: [PlaybackID: String] = [:]
    /// Of every player put on stage, in order.
    var muted: [Bool] { players.map(\.isMuted) }

    func attach(_ player: any Player, as id: PlaybackID) {
        player.isMuted = true
        let playback = controller?.state.playback
        titles[id] = playback?.item.title
        attached.append("\(titles[id] ?? "?") \(playback?.mode.rawValue ?? "?") \(type(of: player))")
        players.append(player)
    }

    func detach(_ id: PlaybackID) { detached.append(titles[id] ?? "?") }

    func handle(_ effect: ShowEffect, state: ShowState) {
        switch effect {
        case .setCover: players.last?.isMuted = true // uncovering has just unmuted the player on stage
        case .notify(let notice): notices.append(notice)
        case .log(let entry):
            guard case .player(let id, let event) = entry.event else { return }
            let ignored = entry.outcome == .handled ? "" : " (ignored)"
            reported.append("\(titles[id] ?? "no player"): \(describe(event))\(ignored)")
        default: break
        }
    }

    private func describe(_ event: PlayerEvent) -> String {
        func text(_ position: Position) -> String {
            "\(position.slide)/\(position.count ?? 0)\(position.isAtEnd ? " end" : "")\(colour.map { " \($0)" } ?? "")"
        }
        return switch event {
        case .started(let position): "started \(text(position))"
        case .positionChanged(let position): "at \(text(position))"
        case .ended: "ended"
        case .failed(let reason): "failed: \(reason)"
        }
    }

    /// The middle of the page on stage. Nil for a video, whose frames move on.
    private var colour: String? {
        guard let player = players.last as? PagedPlayer, let image = player.currentFrame(),
              let pixels = PixelReader(image) else { return nil }
        let pixel = pixels[image.width / 2, image.height / 2]
        return palette.first { pixel.isClose(to: $0.pixel) }?.name ?? "\(pixel)"
    }
}

private struct TimedOut: Error { let what: String; let reported: [String]; let notices: [OperatorNotice] }

/// The real controller, coordinator and factory over a library, with a recording output.
@MainActor final class ShowRig {
    let output = RecordingOutput()
    let coordinator: PlayerCoordinator
    let controller: ShowController

    init(_ library: TestLibrary, _ show: Show) {
        let factory = OwnPlayerFactory(libraryRoot: library.root, outputPixelSize: CGSize(width: 160, height: 90))
        coordinator = PlayerCoordinator(factory: factory, output: output)
        controller = ShowController(state: ShowState(show: show), handler: coordinator)
        coordinator.controller = controller
        output.controller = controller
    }

    func stop() {
        for player in output.players { player.stop() }
    }

    /// Well over what anything here takes, and under the show's own transition timeout.
    func until(_ what: String, _ condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < limit else {
                throw TimedOut(what: what, reported: output.reported, notices: output.notices)
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Sends the event and waits for what it should bring. More may follow before the wait is over: a video runs out.
    private func send(_ event: ShowEvent, expecting report: String) async throws {
        let before = output.reported.count
        controller.send(event)
        try await until(report) { output.reported.dropFirst(before).contains(report) }
    }

    func command(_ command: OperatorCommand, expecting report: String) async throws {
        try await send(.command(command), expecting: report)
    }

    /// One press of the clicker.
    func next(expecting report: String) async throws {
        try await send(.input(.next), expecting: report)
    }

    /// On the last slide the first press only opens the end guard; the second leaves the deck.
    func leaveDeck(expecting report: String) async throws {
        let shown = output.reported.count
        controller.send(.input(.next))
        #expect(output.reported.count == shown)
        try await next(expecting: report)
    }

    /// Waits until the loop video on stage has gone round: its time jumps back.
    func untilTheVideoLoops() async throws {
        let player = try #require(output.players.last as? VideoPlayer)
        var latest = 0.0
        try await until("a loop point") {
            let elapsed = player.mediaTime?.elapsed ?? 0
            defer { latest = elapsed }
            return elapsed < latest - 0.1
        }
    }
}

// MARK: Tests

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ShowRunTests {
    @Test func loopToPDFToImagesToVideoAndBackToTheLoop() async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        try await library.clip("loop.mov", frames: 9)
        try library.pdf("a.pdf", [.red, .green, .blue])
        try library.pictures("b", [.white, Pixel(red: 255, green: 255, blue: 0)])
        try await library.clip("c.mov", frames: 15)
        let show = ShowRig(library, Show(loop: testItem("loop", .video, "loop.mov"),
                                         queue: [testItem("A", .pdf, "a.pdf"), testItem("B", .images, "b"),
                                                 testItem("C", .video, "c.mov")]))
        defer { show.stop() }

        // The clicker does nothing in the loop: the operator starts the queue.
        try await show.command(.goLoop, expecting: "loop: started 1/1")
        // Uncovering the empty stage unmutes in the coordinator; the output must have the last word.
        #expect(show.output.muted == [true])
        try await show.command(.goNextInQueue, expecting: "A: started 1/3 red")
        try await show.next(expecting: "A: at 2/3 green")
        try await show.next(expecting: "A: at 3/3 end blue")
        try await show.leaveDeck(expecting: "B: started 1/2 white")
        try await show.next(expecting: "B: at 2/2 end yellow")
        try await show.leaveDeck(expecting: "C: started 1/1 end")
        // No press: the video runs out and the queue is over.
        try await show.until("the loop") { show.output.reported.suffix(2) == ["C: ended", "loop: started 1/1"] }
        try await show.untilTheVideoLoops()

        #expect(show.output.reported == [
            "loop: started 1/1",
            "A: started 1/3 red", "A: at 2/3 green", "A: at 3/3 end blue",
            "B: started 1/2 white", "B: at 2/2 end yellow",
            "C: started 1/1 end", "C: ended",
            "loop: started 1/1",
        ])
        #expect(show.output.attached == [
            "loop primary VideoPlayer", "A primary PagedPlayer", "B primary PagedPlayer", "C primary VideoPlayer",
            "loop primary VideoPlayer",
        ])
        #expect(show.output.detached == ["loop", "A", "B", "C"])
        #expect(show.output.notices == [])
        #expect(show.controller.state.phase == .loop)
        #expect(show.output.muted == Array(repeating: true, count: show.output.attached.count))
    }

    /// A damaged PDF, a PowerPoint deck and a Keynote deck without a safe-mode copy: there is no engine yet.
    @Test func decksThatCannotPlayFallToSafeModeOrTheLoop() async throws {
        let library = try TestLibrary()
        defer { library.remove() }
        try await library.clip("loop.mov", frames: 9)
        try Data("not a PDF".utf8).write(to: try library.url("damaged.pdf"))
        try library.pictures("damaged-safe", [Pixel(red: 0, green: 255, blue: 255), Pixel(red: 255, green: 0, blue: 255)])
        try Data("slides".utf8).write(to: try library.url("talk.pptx"))
        try library.pictures("talk-safe", [Pixel(red: 128, green: 128, blue: 128), .white])
        try Data("slides".utf8).write(to: try library.url("talk.key"))
        let damaged = testItem("D", .pdf, "damaged.pdf", safeMode: "damaged-safe")
        let powerpoint = testItem("P", .powerpoint, "talk.pptx", safeMode: "talk-safe")
        let keynote = testItem("K", .keynote, "talk.key")
        let show = ShowRig(library, Show(loop: testItem("loop", .video, "loop.mov"), queue: [damaged, powerpoint, keynote]))
        defer { show.stop() }

        try await show.command(.goLoop, expecting: "loop: started 1/1")
        // The deck is prepared while the loop runs, so the operator hears of the damage beforehand.
        try await show.until("the failed preload") { show.output.notices.count == 1 }
        try await show.command(.goNextInQueue, expecting: "D: started 1/2 cyan")
        #expect(show.controller.state.playback?.mode == .safeMode)
        try await show.next(expecting: "D: at 2/2 end magenta")
        try await show.leaveDeck(expecting: "P: started 1/2 grey")
        #expect(show.controller.state.playback?.mode == .safeMode)
        try await show.next(expecting: "P: at 2/2 end white")
        try await show.leaveDeck(expecting: "loop: started 1/1")
        try await show.untilTheVideoLoops()

        #expect(show.output.reported == [
            "loop: started 1/1",
            "D: failed: file cannot be read", "D: started 1/2 cyan", "D: at 2/2 end magenta",
            "no player: failed: format not supported", "P: started 1/2 grey", "P: at 2/2 end white",
            "no player: failed: format not supported", "loop: started 1/1",
        ])
        #expect(show.output.attached == [
            "loop primary VideoPlayer", "D primary PagedPlayer", "D safeMode PagedPlayer", "P safeMode PagedPlayer",
            "loop primary VideoPlayer",
        ])
        #expect(show.output.detached == ["loop", "D", "D", "P"])
        // What the operator sees: for each such deck one notice when it is up next and one when its turn comes.
        #expect(show.output.notices == [
            .preloadFailed(damaged.id, reason: "file cannot be read"),
            .playbackFailed(damaged.id, .primary, reason: "file cannot be read"),
            .preloadFailed(powerpoint.id, reason: "format not supported"),
            .playbackFailed(powerpoint.id, .primary, reason: "format not supported"),
            .preloadFailed(keynote.id, reason: "format not supported"),
            .playbackFailed(keynote.id, .primary, reason: "format not supported"),
        ])
        #expect(show.controller.state.phase == .loop)
        #expect(show.output.muted == Array(repeating: true, count: show.output.attached.count))
    }
}
