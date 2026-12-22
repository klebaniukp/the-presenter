import AppKit
import CoreGraphics
import Foundation
import PresenterCore
import Testing
@testable import PresenterPlayers

// MARK: Helpers

private let pageCount = 31
private let presses = pageCount - 1

/// Each page has a colour of its own, so a picture tells which page it shows.
private func colour(_ page: Int) -> Pixel { Pixel(red: UInt8(page * 8), green: 200, blue: 100) }

/// A background, and enough text and shapes over its lower half that rendering it is real work.
private func writeDeck(_ url: URL) throws {
    let media = CGRect(x: 0, y: 0, width: 960, height: 540)
    try TestPDFs.write(url, pages: pageCount, media: media) { page, context in
        context.setFillColor(TestPDFs.colour(colour(page)))
        context.fill(media)
        for index in 0..<500 {
            context.setFillColor(TestPDFs.colour(index.isMultiple(of: 2) ? .white : .black))
            context.fillEllipse(in: CGRect(x: 20 + (index % 50) * 18, y: 20 + (index / 50) * 20, width: 14, height: 14))
        }
        for line in 0..<10 {
            TestPDFs.drawText("Page \(page), line \(line): the quick brown fox jumps over the lazy dog",
                              at: CGPoint(x: 40, y: 240 - line * 12), on: context)
        }
    }
}

private struct TimedOut: Error { let what: String }

@MainActor private func until(_ what: String, _ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < limit else { throw TimedOut(what: what) }
        try await Task.sleep(for: .milliseconds(1))
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

private func summary(_ durations: [Duration]) -> String {
    let sorted = durations.map(milliseconds).sorted()
    guard let maximum = sorted.last else { return "none" }
    return String(format: "median %.2f ms, maximum %.2f ms (%d samples)", sorted[sorted.count / 2], maximum, sorted.count)
}

// MARK: Tests

@MainActor @Suite(.timeLimit(.minutes(2))) struct SwitchTimeTests {
    /// A press on a prepared slide must put it on the view and report it before the call returns, in under 50 ms.
    @Test func aPreparedSlideAt4KIsSwitchedInUnder50Milliseconds() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("presenter-switch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("deck.pdf")
        try writeDeck(file)

        let player = PagedPlayer.pdf(url: file, outputSize: CGSize(width: 3840, height: 2160))
        player.isMuted = true
        player.view.setFrameSize(NSSize(width: 320, height: 180))
        defer { player.stop() }
        let clock = ContinuousClock()
        var events: [PlayerEvent] = []
        let opened = clock.now
        player.start(at: 1, loops: false) { events.append($0) }
        try await until("started") { !events.isEmpty }
        try await until("slide 2") { player.preparedSlides.contains(2) && !player.isBusy }
        let first = clock.now - opened

        var calls: [Duration] = []
        var preparations: [Duration] = []
        var slide = 1
        for press in 0..<(presses * 2) {
            let forward = press < presses
            let target = forward ? slide + 1 : slide - 1
            try await until("slide \(target) prepared") { player.preparedSlides.contains(target) }

            let reported = events.count
            calls.append(clock.measure { if forward { player.next() } else { player.previous() } })

            // On return, without any wait: the event has arrived and the view's layer holds the new picture.
            #expect(events.count == reported + 1)
            #expect(events.last == .positionChanged(Position(slide: target, count: pageCount, isAtEnd: target == pageCount)))
            let picture = try #require(player.currentFrame())
            let onLayer = player.view.layer?.sublayers?.first?.contents
            #expect((onLayer as AnyObject?) === (picture as AnyObject))

            // The press made room for one more slide: how long until it is there.
            let began = clock.now
            let before = player.preparedSlides
            try await until("the next render") { !player.isBusy }
            let added = player.preparedSlides.subtracting(before).count
            if added > 0 { preparations.append((clock.now - began) / added) }

            #expect((picture.width, picture.height) == (3840, 2160))
            let found = try #require(picture.cropping(to: CGRect(x: 40, y: 40, width: 1, height: 1)).flatMap { PixelReader($0) })[0, 0]
            #expect(found.isClose(to: colour(target)), "slide \(target): \(found)")
            slide = target
        }
        #expect(slide == 1 && calls.count == 60)

        print("Switch time, call: \(summary(calls))")
        print("Switch time, preparation per slide: \(summary(preparations))")
        print(String(format: "Switch time, open and first slides: %.2f ms", milliseconds(first)))
        let median = calls.sorted()[calls.count / 2]
        #expect(median < .milliseconds(50), "median \(milliseconds(median)) ms")
    }
}
