import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import os
import PresenterCore
import PresenterLibrary
import PresenterPlayers
import Testing
import UniformTypeIdentifiers
import VideoToolbox
@testable import PresenterSession

// Crash and restart, end to end: the real library, saver, show file and players, with files made here.
// A crash is a copy of the folders taken while the first session still runs; the next session starts on the copy.
// The first session is closed afterwards, to clean up: that cannot change the copy.

// MARK: - Files

/// A colour of a slide, by which the picture on stage is told from another. The raw value is red, green, blue.
private enum Colour: String {
    case red = "100", green = "010", blue = "001", yellow = "110", magenta = "101", cyan = "011", white = "111"

    var cgColor: CGColor {
        let parts = rawValue.map { $0 == "1" ? 1.0 : 0.0 }
        return CGColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1)
    }

    /// Of the middle of a picture.
    init?(middleOf image: CGImage) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let middle = image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1))
        pixel.withUnsafeMutableBytes { bytes in
            guard let middle, let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            context.draw(middle, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        self.init(rawValue: pixel.prefix(3).map { $0 > 150 ? "1" : "0" }.joined())
    }
}

private struct NotMade: Error {}

private func makePDF(_ url: URL, _ pages: [Colour]) throws {
    var box = CGRect(x: 0, y: 0, width: 160, height: 90)
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    for colour in pages {
        context.beginPDFPage(nil)
        context.setFillColor(colour.cgColor)
        context.fill(box)
        context.endPDFPage()
    }
    context.closePDF()
}

private func makePicture(_ url: URL, _ colour: Colour) throws {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw NotMade() }
    context.setFillColor(colour.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
    guard let image = context.makeImage(),
          let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw NotMade() }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { throw NotMade() }
}

/// Half a second of H.264 without sound, from the software encoder: the hardware one fails now and then while other
/// work encodes (see `TestMovie` in the players' tests).
private func makeVideo(_ url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        AVVideoEncoderSpecificationKey: [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? NotMade() }
    writer.startSession(atSourceTime: .zero)
    let limit = ContinuousClock.now + .seconds(10)
    for frame in 0..<15 {
        while !input.isReadyForMoreMediaData {
            guard ContinuousClock.now < limit, writer.status == .writing else { throw writer.error ?? NotMade() }
            try await Task.sleep(for: .milliseconds(1))
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw NotMade() }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), Int32(frame * 16), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        else { throw writer.error ?? NotMade() }
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? NotMade() }
}

// MARK: - A run of the app

@MainActor private final class Stage: StageOutput {
    private(set) var players: [PlaybackID: any Player] = [:]
    private(set) var lastPhase: ShowPhase? // of the last effect that reached the output

    func attach(_ player: any Player, as id: PlaybackID) {
        player.isMuted = true
        players[id] = player
    }

    func detach(_ id: PlaybackID) { players[id] = nil }
    func handle(_ effect: ShowEffect, state: ShowState) { lastPhase = state.phase }
}

/// Copies the folders from inside a save, when the new file is written and not yet renamed: the disk of a process
/// that ends at that moment.
private final class Trap: Sendable {
    private let armed = OSAllocatedUnfairLock<(from: URL, to: URL)?>(initialState: nil)
    let copied = Record<Bool>()

    func arm(copying from: URL, to: URL) { armed.withLock { $0 = (from, to) } }

    func spring() {
        let places = armed.withLock { armed in
            defer { armed = nil }
            return armed
        }
        guard let places else { return }
        copied.add((try? FileManager.default.copyItem(at: places.from, to: places.to)) != nil)
    }
}

/// One session on the folders in `home`, with everything real. Only its timers are a test's.
@MainActor private final class Run {
    typealias ResumeChecks = @Sendable (Library, Stage) async throws -> Void

    let home: URL
    let session: ShowSession
    let stage = Stage()
    let clock = ManualClock()
    let trap = Trap()
    let disk = Writer() // holds or fails a save before it is made
    let begun = Record<Bool>() // one for each save that was tried
    let writes = Record<Bool>() // one for each save that reached the disk

    var showFile: URL { home.appendingPathComponent("show.json", isDirectory: false) }
    var libraryRoot: URL { home.appendingPathComponent("Library", isDirectory: true) }
    var state: ShowState { session.state }
    var isTransitioning: Bool { if case .transitioning = state.content { true } else { false } }

    init(_ home: URL, resumeChecks: ResumeChecks? = nil) {
        self.home = home
        let places = SessionPlaces(libraryRoot: home.appendingPathComponent("Library", isDirectory: true),
                                   showFile: home.appendingPathComponent("show.json", isDirectory: false))
        let factory = OwnPlayerFactory(libraryRoot: places.libraryRoot, outputPixelSize: CGSize(width: 160, height: 90))
        let write: @Sendable (ShowState) throws -> Void = { [trap, disk, begun, writes, file = places.showFile] state in
            begun.add(true)
            try disk.write(state)
            try ShowFile(url: file, rename: { trap.spring(); return Darwin.rename($0, $1) }).write(state)
            writes.add(true)
        }
        session = ShowSession(
            places: places, factory: factory, output: stage,
            open: { root async throws(LibraryError) in try await Library.open(root: root) },
            write: write,
            resumeChecks: { [stage] library in
                if let resumeChecks { try await resumeChecks(library, stage) } else { await library.resumeUnfinished() }
            },
            sleep: { [clock] in try await clock.sleep($0) }, note: { _ in })
    }

    func launch(sourceLocation: SourceLocation = #_sourceLocation) async {
        await session.launch()
        await settled(sourceLocation: sourceLocation)
    }

    /// Nothing is starting any more.
    func settled(sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("the stage has settled", sourceLocation: sourceLocation) { !isTransitioning }
    }

    func isShowing(_ id: ItemID, slide: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        await eventually("on stage at slide \(slide)", sourceLocation: sourceLocation) {
            guard case .showing(let playback) = state.content else { return false }
            return playback.item.id == id && playback.position.slide == slide
        }
    }

    /// Puts a deck on stage and presses Next up to `slide`.
    func play(_ id: ItemID, to slide: Int) async {
        session.send(.goItem(id))
        await isShowing(id, slide: 1)
        for next in stride(from: 2, through: slide, by: 1) {
            session.send(.next)
            await isShowing(id, slide: next)
        }
    }

    var player: (any Player)? { state.playback.flatMap { stage.players[$0.id] } }
    var colour: Colour? { (player as? any StagePlayer)?.currentFrame().flatMap { Colour(middleOf: $0) } }

    /// Closes, and waits for the saver: a save can still land after `close` (see `nothingIsWrittenAfterClose`), and
    /// would make the folders again while they are removed.
    func end() async {
        let saver = session.stage.saver
        await session.close()
        _ = await saver?.flush()
    }

    /// Returns when everything handed to the saver is written. Does not suspend the main actor, so nothing can
    /// happen on the stage between this and what follows it.
    func drain() {
        guard let saver = session.stage.saver else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await saver.flush()
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 10) == .success, "the saver did not finish")
    }

    /// The state in the show file, as JSON.
    private static func stateOf(_ data: Data?) -> NSDictionary? {
        let file = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return file?["state"] as? NSDictionary
    }

    var isSaved: Bool {
        let now = try? ShowSnapshot.encode(state, savedAt: Date())
        let onDisk = Self.stateOf(try? Data(contentsOf: showFile))
        return onDisk != nil && onDisk == Self.stateOf(now)
    }

    /// The disk holds what it should: the session's state, or, for a launch that started nothing and so changed
    /// nothing (a loop that was starting at the crash), still the file it launched from.
    var owesNothing: Bool { isSaved || (writes.values.isEmpty && state.content == .empty) }
}

/// The folders of one test, and its sessions. Everything is closed and removed at the end, whatever the test does.
@MainActor private final class Bench {
    let folder = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        .appendingPathComponent("PresenterRestartTests-\(UUID().uuidString)", isDirectory: true)
    private var runs: [Run] = []
    private var homes = 0

    static func with(_ body: (Bench) async throws -> Void) async throws {
        let bench = Bench()
        try FileManager.default.createDirectory(at: bench.folder, withIntermediateDirectories: false)
        do {
            try await body(bench)
        } catch {
            await bench.finish()
            throw error
        }
        await bench.finish()
    }

    private func finish() async {
        for run in runs { await run.end() }
        runs = []
        #expect((try? FileManager.default.removeItem(at: folder)) != nil)
    }

    /// A name for folders that are not there yet.
    func newHome() -> URL {
        homes += 1
        return folder.appendingPathComponent("home-\(homes)", isDirectory: true)
    }

    func run(_ home: URL, resumeChecks: Run.ResumeChecks? = nil) -> Run {
        let run = Run(home, resumeChecks: resumeChecks)
        runs.append(run)
        return run
    }

    /// The folders as they are now, saved state and all.
    func crash(_ run: Run, sourceLocation: SourceLocation = #_sourceLocation) throws -> URL {
        run.drain()
        #expect(run.owesNothing, "the show file is behind the session", sourceLocation: sourceLocation)
        let home = newHome()
        try FileManager.default.copyItem(at: run.home, to: home)
        return home
    }

    /// Closes a run and removes its folders, so that many rounds do not pile up.
    func discard(_ run: Run) async {
        await run.end()
        runs.removeAll { $0 === run }
        #expect((try? FileManager.default.removeItem(at: run.home)) != nil)
    }

    func source(_ name: String) throws -> URL {
        let sources = folder.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        return sources.appendingPathComponent(name)
    }
}

// MARK: - A show

private enum LoopKind: Sendable { case picture, video, pdf }

/// What a stocked show holds: loop, situational, and a queue of a five-page PDF and three pictures.
private struct Stock {
    let loop, situational, pdf, pictures: LibraryEntry
    let loopID, situationalID, pdfID, picturesID: ItemID
}

private let pdfPages: [Colour] = [.red, .green, .blue, .yellow, .magenta]
private let picturePages: [Colour] = [.yellow, .magenta, .red]

/// Imports the file and waits for its check.
private func imported(_ url: URL, into library: Library) async throws -> LibraryEntry {
    let changes = await library.changes()
    guard case .added(let added) = try await library.importFile(at: url, progress: { _ in }) else { throw NotMade() }
    return try await checked(added.id, changes)
}

/// A first run on empty folders: imports through the session's library, builds the show and starts the loop.
@MainActor private func stocked(_ bench: Bench, loop: LoopKind = .picture,
                                armed: Bool = false) async throws -> (Run, Stock) {
    let run = bench.run(bench.newHome())
    await run.launch()
    let library = try #require(run.session.library)

    let loopFile: URL
    switch loop {
    case .picture:
        loopFile = try bench.source("loop.png")
        try makePicture(loopFile, .white)
    case .video:
        loopFile = try bench.source("loop.mov")
        try await makeVideo(loopFile)
    case .pdf:
        loopFile = try bench.source("loop.pdf")
        try makePDF(loopFile, [.white])
    }
    let situationalFile = try bench.source("situational.png")
    try makePicture(situationalFile, .cyan)
    let pdfFile = try bench.source("talk.pdf")
    try makePDF(pdfFile, pdfPages)
    let pictureFolder = try bench.source("photos")
    try FileManager.default.createDirectory(at: pictureFolder, withIntermediateDirectories: false)
    for (index, colour) in picturePages.enumerated() {
        try makePicture(pictureFolder.appendingPathComponent("\(index + 1).png"), colour)
    }

    var entries: [LibraryEntry] = []
    for file in [loopFile, situationalFile, pdfFile, pictureFolder] {
        entries.append(try await imported(file, into: library))
    }
    let items = entries.map { $0.makeItem() }
    run.session.edit {
        $0.loop = items[0]
        $0.situational = items[1]
        $0.queue = [items[2], items[3]]
        $0.isSituationalArmed = armed
    }
    // The session hears of the finished checks on its own stream, maybe a moment later.
    await eventually("the show is up to date") {
        let show = run.state.show
        let held = [show.loop, show.situational].compactMap(\.self) + show.queue
        return held.map(\.safeMode) == entries.map(\.safeMode) && held.map(\.preflight) == entries.map(\.report.result)
    }
    run.session.send(.goLoop)
    await run.isShowing(items[0].id, slide: 1)
    let stock = Stock(loop: entries[0], situational: entries[1], pdf: entries[2], pictures: entries[3],
                      loopID: items[0].id, situationalID: items[1].id, pdfID: items[2].id, picturesID: items[3].id)
    return (run, stock)
}

/// A second run on a crash copy.
@MainActor private func restarted(_ bench: Bench, _ home: URL,
                                  sourceLocation: SourceLocation = #_sourceLocation) async -> Run {
    let run = bench.run(home)
    await run.launch(sourceLocation: sourceLocation)
    #expect(run.session.status.isRunning, sourceLocation: sourceLocation)
    return run
}

/// The names in a folder, sorted; none if it is not there.
private func names(_ folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

/// The interruption as it is written. `ShowSnapshot.decode` would make one out of a deck that is on stage.
private func interruption(in showFile: URL) throws -> Interruption? {
    struct Written: Decodable {
        struct State: Decodable { let interruption: Interruption? }
        let state: State
    }
    return try JSONDecoder().decode(Written.self, from: Data(contentsOf: showFile)).state.interruption
}

// MARK: - Rounds

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

private struct Offered: Equatable {
    let item: ItemID
    let slide: Int
    let wasStarting: Bool
}

/// The offer due after a crash in `state`.
private func offerDue(after state: ShowState) -> Offered? {
    if let playback = state.playback, playback.source == .item {
        let isStarting = if case .transitioning = state.content { true } else { false }
        return Offered(item: playback.item.id, slide: playback.position.slide, wasStarting: isStarting)
    }
    return state.interruption.map { Offered(item: $0.point.item.id, slide: $0.point.slide, wasStarting: $0.wasStarting) }
}

/// What must run after a crash in `state`, by the table "What goes on stage" of the spec, for a show that has a
/// loop and a situational item. Nil: nothing.
private func sourceDue(after state: ShowState) -> ContentSource? {
    let isStarting = if case .transitioning = state.content { true } else { false }
    return switch (state.playback?.source, isStarting) {
    case (.loop?, true): nil
    case (.situational?, true): .loop
    case (.situational?, false): .situational
    case (.item?, _): state.show.isSituationalArmed ? .situational : .loop
    case (.loop?, false), (nil, _): .loop
    }
}

/// Anything an operator or a speaker may do.
@MainActor private func doSomething(_ run: Run, _ stock: Stock, _ random: inout Seeded) {
    let session = run.session
    switch Int.random(in: 0..<13, using: &random) {
    case 0: session.send(.goLoop)
    case 1: session.send(.goSituational)
    case 2: session.send(.goNextInQueue)
    case 3: session.send(.goItem(Bool.random(using: &random) ? stock.pdfID : stock.picturesID))
    case 4:
        if let offer = session.offer {
            session.send(.returnTo(offer.item.id, slide: offer.slide))
        } else {
            session.send(.returnTo(stock.pdfID, slide: Int.random(in: 1...5, using: &random)))
        }
    case 5: session.send(.dismissResume)
    case 6, 7, 8: session.send(.next)
    case 9: session.send(.previous)
    case 10: session.send(.black)
    case 11: session.send(.freeze)
    default:
        session.edit {
            $0.queue.reverse()
            $0.isSituationalArmed.toggle()
        }
    }
}

/// Starts the first of `items` that is neither on stage nor prepared, so that its player cannot be there at once.
@MainActor private func startUnprepared(in run: Run, _ items: [ItemID]) {
    let taken = [run.state.playback?.item.id, run.state.preload?.itemID]
    if let id = items.first(where: { !taken.contains($0) }) { run.session.send(.goItem(id)) }
}

// MARK: - Tests

private struct OnStage: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var loop = LoopKind.picture
    var isArmed = false
    var isPDF = true

    static let all = [
        OnStage(testDescription: "PDF deck, loop"),
        OnStage(testDescription: "picture deck, loop", isPDF: false),
        OnStage(testDescription: "PDF deck, situational armed", isArmed: true),
        OnStage(testDescription: "PDF deck, video loop", loop: .video),
    ]
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct RestartTests {
    // MARK: A deck on stage

    @Test(arguments: OnStage.all) fileprivate func aDeckOnStageAtTheCrashIsOfferedAndTaken(_ given: OnStage) async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench, loop: given.loop, armed: given.isArmed)
            let (deck, pages, slide) = given.isPDF ? (stock.pdfID, pdfPages, 3) : (stock.picturesID, picturePages, 2)
            await first.play(deck, to: slide)
            #expect(first.colour == pages[slide - 1])

            let run = await restarted(bench, try bench.crash(first))
            #expect(run.session.status.library == .open)
            #expect(run.session.status.isSaving)
            #expect(run.state.phase == (given.isArmed ? .situational : .loop))
            #expect(run.state.playback?.item.id == (given.isArmed ? stock.situationalID : stock.loopID))
            if given.isArmed {
                #expect(run.colour == .cyan)
            } else if given.loop == .picture {
                #expect(run.colour == .white)
            } else {
                #expect(run.player is VideoPlayer)
                #expect((run.player as? VideoPlayer)?.currentFrame() != nil)
            }
            let offer = try #require(run.session.offer)
            #expect(offer.item.id == deck)
            #expect(offer.slide == slide)
            #expect(!offer.wasStarting && !offer.isMissing)
            #expect(run.state.queueAnchor == deck)
            run.drain()
            #expect(run.isSaved)
            #expect(try interruption(in: run.showFile)?.point.slide == slide)

            run.session.send(.returnTo(offer.item.id, slide: offer.slide))
            await run.isShowing(deck, slide: slide)
            #expect(run.state.phase == .presenting)
            #expect(run.colour == pages[slide - 1])
            #expect(run.session.offer == nil)
            run.drain()
            #expect(run.isSaved)
            #expect(try interruption(in: run.showFile) == nil)
        }
    }

    @Test func theOfferSurvivesFurtherCrashesUntilItIsAnswered() async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)

            let second = await restarted(bench, try bench.crash(first))
            let offer = try #require(second.session.offer)
            let third = await restarted(bench, try bench.crash(second))
            #expect(third.session.offer == offer)
            #expect(third.state.phase == .loop)

            // What is not an answer leaves it.
            third.session.send(.goSituational)
            await third.settled()
            third.session.send(.black)
            let fourth = await restarted(bench, try bench.crash(third))
            #expect(fourth.session.offer == offer) // the time of the first crash too
            #expect(fourth.state.cover == .black)
            #expect(fourth.state.playback?.source == .situational)
            #expect(try interruption(in: fourth.showFile)?.point.slide == 3)

            fourth.session.send(.returnTo(offer.item.id, slide: offer.slide))
            await fourth.isShowing(stock.pdfID, slide: 3)
            #expect(fourth.colour == .blue)
        }
    }

    @Test(arguments: [false, true]) func aDismissedOfferDoesNotComeBack(afterACleanClose: Bool) async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)
            let second = await restarted(bench, try bench.crash(first))
            #expect(second.session.offer != nil)
            second.session.send(.dismissResume)
            #expect(second.session.offer == nil)

            let home: URL
            if afterACleanClose {
                await second.end()
                home = second.home
            } else {
                home = try bench.crash(second)
            }
            let third = await restarted(bench, home)
            #expect(third.session.offer == nil)
            #expect(third.state.interruption == nil)
            #expect(third.state.phase == .loop)
            third.drain()
            #expect(try interruption(in: third.showFile) == nil)
        }
    }

    /// Nothing yields between the command and the copy, so the player cannot report that it has started.
    @Test(arguments: [1, 2]) func aDeckThatWasStillStartingIsOffered(atSlide slide: Int) async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            // Not the next in the queue, so no player is prepared for it.
            first.session.send(slide == 1 ? .goItem(stock.picturesID) : .returnTo(stock.picturesID, slide: slide))
            #expect(first.isTransitioning)
            let home = try bench.crash(first)
            #expect(first.isTransitioning)

            let run = await restarted(bench, home)
            #expect(run.state.phase == .loop)
            let offer = try #require(run.session.offer)
            #expect(offer.item.id == stock.picturesID && offer.slide == slide)
            #expect(offer.wasStarting && !offer.isMissing)
            #expect(run.state.queueAnchor == nil) // never seen, so the queue is where it was
            #expect(run.state.lastPresented == nil)

            run.session.send(.returnTo(offer.item.id, slide: offer.slide))
            await run.isShowing(stock.picturesID, slide: slide)
            #expect(run.colour == picturePages[slide - 1])
            #expect(run.session.offer == nil)
        }
    }

    @Test(arguments: [false, true]) func aBlackOutputIsStillBlackAfterTheCrash(overADeck: Bool) async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            if overADeck { await first.play(stock.pdfID, to: 2) }
            first.session.send(.black)
            #expect(first.state.phase == .black)

            let run = await restarted(bench, try bench.crash(first))
            #expect(run.state.phase == .black)
            #expect(run.state.cover == .black)
            #expect(run.state.playback?.item.id == stock.loopID) // the loop runs behind it
            #expect(run.session.offer?.slide == (overADeck ? 2 : nil))
            run.drain()
            #expect(run.isSaved)
            #expect(try ShowSnapshot.decode(Data(contentsOf: run.showFile)).cover == .black)

            run.session.send(.black)
            #expect(run.state.phase == .loop)
            #expect(run.colour == .white)
        }
    }

    // MARK: A clean end

    @Test func aCleanCloseAfterTheDeckWasLeftGivesNoOffer() async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)
            first.session.send(.goLoop)
            await first.isShowing(stock.loopID, slide: 1)
            let show = first.state.show
            await first.end()

            // The same folders: closing has let go of the library.
            let run = await restarted(bench, first.home)
            #expect(run.session.status.library == .open)
            #expect(run.session.status.isSaving)
            #expect(run.session.offer == nil)
            #expect(run.state.phase == .loop)
            #expect(run.state.show == show)
            #expect(run.colour == .white)
        }
    }

    /// `close` leaves the stage as it is, so for the next launch a deck that was on it is one to offer, as after a
    /// crash (spec, question 1).
    @Test func aCleanCloseWithADeckOnStageStillOffersIt() async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)
            await first.end()

            let run = await restarted(bench, first.home)
            #expect(run.state.phase == .loop)
            #expect(run.session.offer?.item.id == stock.pdfID)
            #expect(run.session.offer?.slide == 3)
        }
    }

    /// A player or a timer may speak while `close` waits for the last save. What that changes is written after
    /// `close` has returned, when the file may be another copy's.
    @Test func nothingIsWrittenAfterClose() async throws {
        try await Bench.with { bench in
            let (run, stock) = try await stocked(bench)
            await run.play(stock.picturesID, to: 3)
            run.drain()
            // A save that failed is still owed, so `close` has one to make.
            run.disk.fails = true
            run.session.send(.next) // on the last slide: opens the end guard
            run.drain()
            run.disk.fails = false
            run.disk.holdNext() // the save that `close` makes
            run.disk.holdNext() // and whatever comes after it
            let before = run.begun.values.count
            let saver = try #require(run.session.stage.saver)
            let close = Task { await run.session.close() }
            await eventually("close is saving") { run.begun.values.count == before + 1 }
            run.clock.pass(3) // the end guard runs out: a change while the last save is under way
            await eventually("the guard is gone") { run.state.playback?.endGuard == nil }
            run.disk.release()
            await close.value
            let atClose = try Data(contentsOf: run.showFile)
            run.disk.release()
            _ = await saver.flush()
            let later = try Data(contentsOf: run.showFile)
            withKnownIssue("close returns with a later state still on its way to the file") {
                #expect(later == atClose)
            }
        }
    }

    // MARK: The library between the runs

    /// The file the show was made from is then spoilt, so what is seen can only come from the new safe-mode copy.
    @Test(arguments: [false, true]) func anEntryCheckedAgainBetweenTheRunsPlaysFromItsNewFolder(isTheLoop: Bool) async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench, loop: isTheLoop ? .pdf : .picture)
            if !isTheLoop { await first.play(stock.pdfID, to: 3) }
            let home = try bench.crash(first)

            let entry = isTheLoop ? stock.loop : stock.pdf
            let library = try await Library.open(root: home.appendingPathComponent("Library", isDirectory: true))
            let changes = await library.changes()
            try await library.recheck(entry.id)
            let new = try await checked(entry.id, changes)
            await library.close()
            let oldFolder = try #require(entry.safeMode?.directory)
            let newFolder = try #require(new.safeMode?.directory)
            try #require(oldFolder.contains("/assets-1/"))
            try #require(newFolder.contains("/assets-2/"))
            let root = home.appendingPathComponent("Library", isDirectory: true)
            let oldAssets = root.appendingPathComponent(oldFolder).deletingLastPathComponent()
            let newAssets = root.appendingPathComponent(newFolder).deletingLastPathComponent()
            #expect(exists(oldAssets)) // the next open deletes it
            try Data("no".utf8).write(to: root.appendingPathComponent(entry.libraryPath))

            let run = await restarted(bench, home)
            #expect(!exists(oldAssets))
            #expect(exists(newAssets))
            if isTheLoop {
                #expect(run.state.show.loop?.safeMode == new.safeMode)
                await run.isShowing(stock.loopID, slide: 1)
                #expect(run.state.playback?.mode == .safeMode)
                #expect(run.colour == .white)
            } else {
                #expect(run.state.show.queue.first?.safeMode == new.safeMode)
                let offer = try #require(run.session.offer)
                #expect(offer.item.safeMode == new.safeMode)
                run.session.send(.returnTo(offer.item.id, slide: offer.slide))
                await run.isShowing(stock.pdfID, slide: 3)
                #expect(run.state.playback?.mode == .safeMode)
                #expect(run.colour == .blue)
            }
        }
    }

    @Test func anEntryRemovedBetweenTheRunsKeepsItsItemWithARedBadge() async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 2)
            let home = try bench.crash(first)
            let library = try await Library.open(root: home.appendingPathComponent("Library", isDirectory: true))
            try await library.remove(stock.pdf.id)
            await library.close()

            let run = await restarted(bench, home)
            #expect(run.state.phase == .loop)
            #expect(run.colour == .white)
            #expect(run.state.show.queue.map(\.id) == [stock.pdfID, stock.picturesID])
            #expect(run.state.show.queue[0].preflight == ShowSession.missingEntry)
            #expect(run.state.show.queue[0].preflight.status == .red)
            #expect(run.state.show.queue[1].preflight == stock.pictures.report.result)
            let offer = try #require(run.session.offer)
            #expect(offer.isMissing && offer.slide == 2 && offer.item.id == stock.pdfID)
            #expect(offer.item.preflight == ShowSession.missingEntry)

            let state = run.state
            run.session.send(.returnTo(offer.item.id, slide: offer.slide))
            #expect(run.state == state) // ignored
            run.drain()
            #expect(run.isSaved)

            let again = await restarted(bench, try bench.crash(run))
            #expect(again.session.offer == offer)
            again.session.send(.goNextInQueue) // on to the deck that is there
            await again.isShowing(stock.picturesID, slide: 1)
            #expect(again.colour == .yellow)
        }
    }

    /// Spec, U5: "good show with a damaged library".
    @Test func aDamagedLibraryDoesNotStopTheRestore() async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)
            let home = try bench.crash(first)
            try Data("no".utf8).write(to: home.appendingPathComponent("Library/library.json"))

            let run = await restarted(bench, home)
            #expect(run.session.status.library == .failed(.damaged))
            #expect(run.session.status.isSaving)
            #expect(run.colour == .white)
            let offer = try #require(run.session.offer)
            #expect(offer.slide == 3 && !offer.isMissing)
            run.session.send(.returnTo(offer.item.id, slide: offer.slide))
            await run.isShowing(stock.pdfID, slide: 3)
            #expect(run.colour == .blue)
            run.drain()
            #expect(run.isSaved)
        }
    }

    // MARK: The show file

    enum Cut: CaseIterable, Sendable { case everything, allButOneByte, half, theLastByte }

    @Test(arguments: Cut.allCases) func aShowFileCutShortGivesAFreshShowAndIsKept(_ cut: Cut) async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)
            let home = try bench.crash(first)
            let file = home.appendingPathComponent("show.json", isDirectory: false)
            let whole = try Data(contentsOf: file)
            let length = switch cut {
            case .everything: 0
            case .allButOneByte: 1
            case .half: whole.count / 2
            case .theLastByte: whole.count - 1
            }
            let left = whole.prefix(length)
            try left.write(to: file)

            let run = await restarted(bench, home)
            guard case .unreadable(.corrupt, let aside?) = run.session.status.show else {
                Issue.record("not unreadable and kept aside: \(String(describing: run.session.status.show))")
                return
            }
            #expect(try Data(contentsOf: aside) == left)
            #expect(run.state.show == Show())
            #expect(run.state.phase == .black && run.state.content == .empty)
            #expect(run.session.offer == nil)
            #expect(run.session.status.isSaving)
            #expect(run.session.library != nil)
            #expect(names(home) == ["Library", aside.lastPathComponent]) // nothing to save yet

            // The library is whole, and the new show is saved beside the bad file.
            let loop = stock.loop.makeItem()
            run.session.edit { $0.loop = loop }
            run.session.send(.goLoop)
            await run.isShowing(loop.id, slide: 1)
            #expect(run.colour == .white)
            let again = await restarted(bench, try bench.crash(run))
            #expect(again.state.show == run.state.show)
            #expect(again.state.phase == .loop)
            #expect(try Data(contentsOf: again.home.appendingPathComponent(aside.lastPathComponent)) == left)
        }
    }

    /// The crash comes inside a save: the new file is written and not yet renamed over the old one.
    @Test(arguments: [false, true]) func aWriteCutShortLeavesAFileThatIsIgnored(isHalfWritten: Bool) async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)
            first.drain()
            let home = bench.newHome()
            first.trap.arm(copying: first.home, to: home)
            first.session.send(.goLoop) // the save that is cut short
            first.drain()
            try #require(first.trap.copied.values == [true])
            let leftover = try #require(names(home).first { $0.hasPrefix("show.json.new-") })
            #expect(names(home) == ["Library", "show.json", leftover])
            if isHalfWritten {
                let file = home.appendingPathComponent(leftover)
                let data = try Data(contentsOf: file)
                try data.prefix(data.count / 2).write(to: file)
            }

            let run = await restarted(bench, home)
            // The old file: the deck was on stage.
            #expect(run.state.phase == .loop)
            #expect(run.session.offer?.item.id == stock.pdfID)
            #expect(run.session.offer?.slide == 3)
            run.session.send(.goSituational)
            await run.settled()
            run.drain()
            #expect(run.isSaved)
            await run.end()
            #expect(names(home).contains("show.json"))
            withKnownIssue("nothing removes a show.json.new-<UUID> file that a crash left behind") {
                #expect(names(home) == ["Library", "show.json"])
            }
        }
    }

    // MARK: A check

    /// The crash comes while the check of a fresh import runs.
    @Test func aCheckUnfinishedAtTheCrashIsResumedOnceTheStageIsUp() async throws {
        try await Bench.with { bench in
            let (first, _) = try await stocked(bench)
            let library = try #require(first.session.library)
            // Long enough that its check is still running when the folders are copied.
            let file = try bench.source("long.pdf")
            try makePDF(file, (0..<40).map { pdfPages[$0 % pdfPages.count] })
            guard case .added(let entry) = try await library.importFile(at: file, progress: { _ in }) else {
                Issue.record("not added")
                return
            }
            let item = entry.makeItem()
            first.session.edit { $0.queue.append(item) }
            let home = try bench.crash(first)
            let record = home.appendingPathComponent("Library/\(entry.libraryPath)").deletingLastPathComponent()
                .appendingPathComponent("item.json")
            let onDisk = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
            try #require(onDisk["processing"] as? String == "waiting", "the check ended before the copy")
            try #require(onDisk["attempts"] as? Int == 1)

            // What the stage showed, and what the entry was, when the session asked for the checks.
            let atResume = Record<(ShowPhase?, LibraryEntry.Processing?)>()
            let run = bench.run(home, resumeChecks: { library, stage in
                let phase = await stage.lastPhase
                let processing = await library.entries.first { $0.id == entry.id }?.processing
                atResume.add((phase, processing))
                await library.resumeUnfinished()
            })
            await run.launch()
            #expect(run.state.phase == .loop)
            await eventually("asked for the checks") { !atResume.values.isEmpty }
            #expect(atResume.values.count == 1)
            #expect(atResume.values.first?.0 == .loop)
            #expect(atResume.values.first?.1 == .waiting)

            await eventually("the check has ended and reached the show") {
                run.state.show.queue.last?.preflight.status == .green && run.state.show.queue.last?.safeMode != nil
            }
            let root = home.appendingPathComponent("Library", isDirectory: true)
            await eventually("nothing left of the first attempt") {
                names(root.appendingPathComponent("staging", isDirectory: true)).isEmpty
            }
            run.drain()
            #expect(run.isSaved)
        }
    }

    // MARK: Two at once

    @Test func aSecondSessionOnTheSameFoldersPlaysAndDoesNotSave() async throws {
        try await Bench.with { bench in
            let (first, stock) = try await stocked(bench)
            await first.play(stock.pdfID, to: 3)
            first.drain()
            let saved = try Data(contentsOf: first.showFile)

            let second = bench.run(first.home)
            let launch = Task { await second.session.launch() }
            await eventually("asks again") { second.clock.pending == [0.25, 5] }
            second.clock.pass(5)
            await launch.value
            second.clock.pass(0.25) // the open task ends
            await second.settled()
            #expect(second.session.status.library == .failed(.inUse))
            #expect(!second.session.status.isSaving)
            #expect(second.colour == .white)
            let offer = try #require(second.session.offer)
            #expect(offer.slide == 3)

            second.session.send(.returnTo(offer.item.id, slide: offer.slide))
            await second.isShowing(stock.pdfID, slide: 3)
            #expect(second.colour == .blue)
            second.session.send(.next)
            await second.isShowing(stock.pdfID, slide: 4)
            second.session.edit { $0.queue.removeAll { $0.id == stock.picturesID } }
            second.session.send(.goLoop)
            await second.settled()
            second.drain()
            #expect(try Data(contentsOf: first.showFile) == saved)
            await second.session.close()
            #expect(try Data(contentsOf: first.showFile) == saved)
            #expect(names(first.home) == ["Library", "show.json"])

            // The first one goes on saving, and its show is the one that comes back.
            first.session.send(.next)
            await first.isShowing(stock.pdfID, slide: 4)
            let run = await restarted(bench, try bench.crash(first))
            #expect(run.session.offer?.slide == 4)
            #expect(run.state.show.queue.count == 2)
        }
    }

    // MARK: Many crashes

    /// Twenty runs, each on what the one before left. Every fourth crash comes inside a save.
    @Test func twentyCrashesInARowKeepTheShowAndTheFoldersInOrder() async throws {
        try await Bench.with { bench in
            var random = Seeded(state: 20_261_222)
            var (run, stock) = try await stocked(bench)
            let libraryFiles = Self.files(under: run.libraryRoot)
            var onDisk = run.state // the state the show file holds
            var midSave = 0, whileStarting = 0, offers = 0

            for round in 1...20 {
                for _ in 0..<Int.random(in: 1...5, using: &random) {
                    doSomething(run, stock, &random)
                    if Bool.random(using: &random) { await run.settled() }
                }
                // Every fourth round crashes with a start under way, whatever the moves have left.
                if round % 4 == 2 {
                    await run.settled()
                    startUnprepared(in: run, [stock.pdfID, stock.picturesID, stock.situationalID, stock.loopID])
                    #expect(run.isTransitioning, "round \(round)")
                }
                let home: URL
                if round.isMultiple(of: 4) {
                    await run.settled()
                    run.drain()
                    if !run.writes.values.isEmpty { onDisk = run.state }
                    home = bench.newHome()
                    run.trap.arm(copying: run.home, to: home)
                    run.session.edit { $0.isSituationalArmed.toggle() }
                    run.drain()
                    try #require(run.trap.copied.values == [true])
                    midSave += 1
                } else {
                    home = try bench.crash(run)
                    if !run.writes.values.isEmpty { onDisk = run.state }
                }
                await bench.discard(run)
                let atCrash = onDisk
                if case .transitioning = atCrash.content { whileStarting += 1 }

                run = await restarted(bench, home)
                let comment: Comment = "round \(round)"
                guard case .restored = run.session.status.show else {
                    Issue.record("the show was not restored in round \(round)")
                    return
                }
                #expect(run.session.status.library == .open, comment)
                #expect(run.session.status.isSaving, comment)
                #expect(run.state.show == atCrash.show, comment)
                #expect(run.state.playback?.source == sourceDue(after: atCrash), comment)
                // A freeze is not restored; black is, over whatever runs.
                let isBlack = atCrash.cover == .black && sourceDue(after: atCrash) != nil
                #expect(run.state.cover == (isBlack ? .black : .none), comment)
                let offered = run.session.offer.map {
                    Offered(item: $0.item.id, slide: $0.slide, wasStarting: $0.wasStarting)
                }
                #expect(offered == offerDue(after: atCrash), comment)
                if offered != nil { offers += 1 }
            }

            // The rounds have been through what they are for.
            #expect(midSave == 5)
            #expect(whileStarting >= 5)
            #expect(offers > 0)

            run.drain()
            #expect(run.owesNothing)
            await run.end()
            #expect(Self.files(under: run.libraryRoot) == libraryFiles)
            let beside = names(run.home)
            #expect(beside.filter { !$0.hasPrefix("show.json.new-") } == ["Library", "show.json"])
            withKnownIssue("nothing removes the file of a save that a crash cut short: one is left for each") {
                #expect(beside == ["Library", "show.json"])
            }
        }
    }

    /// Every file and folder under `folder`.
    private static func files(under folder: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }
}
