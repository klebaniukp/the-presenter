import CoreGraphics
import EngineKit
import EngineKitTesting
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

@testable import KeynoteSpikeKit

/// A pretend Keynote with one document: a list of slides with builds, and a show that ends
/// after the last one. Events it does not know fail, so a wrong event shows in a test.
final class FakeKeynote {
    static let pid = 4242
    static let editorWindow = 1, showWindow = 2
    static let finder = FrontmostApp(pid: 100, name: "Finder")

    var pid: Int? = FakeKeynote.pid
    var documents = 1
    var documentName = "K1"
    /// Build clicks on each slide; its count is the slide count.
    var builds = [0, 0, 0]
    var skipped: Set<Int> = []
    var position = 2
    var buildsDone = 0
    var playing = false
    var showOnScreen = false
    var switcher: Int?
    var frozen = false
    var notes: [Int: String] = [:]
    var front = FakeKeynote.finder

    /// What the end of the show looks like from outside.
    var endClearsPlaying = true
    var endClosesWindow = true
    var neverEnds = false
    var showCommandJumps = true
    var documentAppearsOnOpen = true
    /// The slide `current slide` goes back to when a show ends.
    var editorSlide: Int?
    var afterEnd: Duration = .milliseconds(5)
    var onPause: () -> Void = {}

    /// Overrides the usual answer for events with this name.
    var overrides: [String: (AppleEvent) -> FakeResponse] = [:]
    var opened: [URL] = []
    var output: [String] = []
    var records: [LogRecord] = []
    var pauses: [Duration] = []

    lazy var sender = FakeSender { [unowned self] in respond(to: $0) }
    lazy var askingSender = FakeSender { [unowned self] in respond(to: $0) }

    var sentNames: [String] { sender.sent.map(\.name) }
    /// Everything that is not a read.
    var commands: [String] { sentNames.filter { !$0.hasPrefix("read ") } }
    var text: String { output.joined(separator: "\n") }

    func records(row: String) -> [LogRecord] { records.filter { $0.row == row } }

    func startShow(at slide: Int) {
        (position, buildsDone, playing, showOnScreen) = (slide, 0, true, true)
    }

    private func next() {
        guard playing || showOnScreen else { return }
        if buildsDone < builds[position - 1] {
            buildsDone += 1
        } else if let following = (position..<builds.count).map({ $0 + 1 }).first(where: { !skipped.contains($0) }) {
            (position, buildsDone) = (following, 0)
        } else if !neverEnds {
            if endClearsPlaying { playing = false }
            if endClosesWindow { showOnScreen = false }
            if let editorSlide { position = editorSlide }
        }
    }

    private func previous() {
        if position > 1 { (position, buildsDone) = (position - 1, 0) }
    }

    private func respond(to event: AppleEvent) -> FakeResponse {
        if let override = overrides[event.name] { return override(event) }
        switch event.name {
        case "read version": return .reply(.text("14.5"))
        case "read document count": return .reply(.int(documents))
        case "read document name": return .reply(.text(documentName))
        case "read slide count": return .reply(.int(builds.count))
        case "read slide number": return .reply(.int(position))
        case "read current slide skipped": return .reply(.bool(skipped.contains(position)))
        case "read skipped": return .reply(.bool(skipped.contains(Self.slideIndex(event))))
        case "read playing": return .reply(.bool(playing))
        case "read slide switcher visible": return .reply(.bool(switcher != nil))
        case "read frozen": return .reply(.bool(frozen))
        case "read auto play", "read auto loop", "read auto restart": return .reply(.bool(false))
        case "read presenter notes": return .reply(.text(notes[Self.slideIndex(event)] ?? ""))
        case "start":
            guard case .object(.index(_, let slide, _)) = event.params["kfro"] else { break }
            startShow(at: slide)
        case "stop", "stop slideshow (application)": (playing, showOnScreen) = (false, false)
        case "show next", "show next (application)", "burst show next", "burst show next (application)": next()
        case "show previous", "show previous (application)": previous()
        case "show":
            guard case .object(.index(_, let slide, _)) = event.direct else { break }
            if showCommandJumps { position = slide }
        case "show slide switcher": switcher = position
        case "move slide switcher forward": switcher? += 1
        case "move slide switcher backward": switcher? -= 1
        case "accept slide switcher": if let chosen = switcher { (position, switcher) = (chosen, nil) }
        case "cancel slide switcher": switcher = nil
        case "set frozen": frozen = event.params["data"] == .bool(true)
        case "export png", "export pdf": return export(event)
        default: return .fail(AEFailure(code: -1708))
        }
        return .reply(.none)
    }

    private static func slideIndex(_ event: AppleEvent) -> Int {
        guard case .object(.property(_, of: .index(_, let slide, _))) = event.direct else { return 0 }
        return slide
    }

    /// Writes what Keynote would: a folder of images or one PDF, without skipped slides left out.
    private func export(_ event: AppleEvent) -> FakeResponse {
        guard case .file(let destination) = event.params["kfil"] else { return .fail(AEFailure(code: -50)) }
        if event.name == "export png" {
            try! FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for slide in 1...builds.count {
                try! Self.png.write(to: destination.appending(path: "slide.00\(slide).png"))
            }
        } else {
            var box = CGRect(x: 0, y: 0, width: 640, height: 360)
            let context = CGContext(destination as CFURL, mediaBox: &box, nil)!
            for _ in 1...builds.count {
                context.beginPDFPage(nil)
                context.endPDFPage()
            }
            context.closePDF()
        }
        return .reply(.none)
    }

    /// A 1x1 image.
    private static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!

    private func window(_ id: Int, width: CGFloat) -> WindowInfo {
        WindowInfo(
            id: id, pid: Self.pid, layer: 0, bounds: CGRect(x: 0, y: 0, width: width, height: 720), displayID: 7)
    }

    var timings: Timings {
        var timings = Timings()
        timings.poll = .milliseconds(1)
        timings.effect = .milliseconds(20)
        timings.showStart = .milliseconds(50)
        timings.open = .milliseconds(50)
        timings.settle = .milliseconds(10)
        timings.settleLimit = .milliseconds(100)
        timings.afterEnd = afterEnd
        timings.watchPoll = .milliseconds(50)
        return timings
    }

    var environment: Environment {
        Environment(
            sender: sender, askingSender: askingSender,
            app: { [unowned self] in AppStatus(pid: pid, version: "14.5") },
            windows: { [unowned self] _ in
                [window(Self.editorWindow, width: 800)]
                    + (showOnScreen ? [window(Self.showWindow, width: 1280)] : [])
            },
            displays: { [DisplayInfo(id: 7, bounds: CGRect(x: 0, y: 0, width: 1280, height: 720))] },
            frontmost: { [unowned self] in front },
            openDeck: { [unowned self] deck in
                opened.append(deck)
                pid = Self.pid
                if documentAppearsOnOpen { documents = 1 }
            },
            pause: { [unowned self] in
                pauses.append($0)
                onPause()
            },
            output: { [unowned self] in output.append($0) },
            log: { [unowned self] in records.append($0) },
            readLog: { [unowned self] in (records, 0) },
            timings: timings)
    }

    @discardableResult
    func run(_ arguments: String..., in directory: URL = URL(filePath: "/nowhere/")) -> Int32 {
        KeynoteSpikeKit.run(arguments: arguments, directory: directory, environment: environment)
    }
}

/// A temporary folder that goes away with the value.
final class Folder {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "keynote-spike-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL {
        let file = url.appending(path: name)
        try! Data().write(to: file)
        return file
    }
}
