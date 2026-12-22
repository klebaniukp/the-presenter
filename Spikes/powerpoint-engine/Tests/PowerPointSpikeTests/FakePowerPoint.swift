import CoreGraphics
import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import EngineKitTesting
import Foundation

@testable import powerpoint_spike

let fakePID = 4242

/// A PowerPoint that understands the events of `Sdef` and nothing else: an event built with a wrong
/// code gets "no such object", as from the real app. Used from one test at a time.
final class FakePowerPoint: @unchecked Sendable {
    enum Ending { case closesWindow, stateDone, never }

    var running = true
    var presentations = 1
    var slides = 6
    /// Clicks left on a slide before Next leaves it.
    var builds: [Int: Int] = [:]
    var slide = 1
    var showRunning = false
    var state = Sdef.values["slide show state running"]!
    var ending = Ending.closesWindow
    var gotoViews = [Sdef.showView]
    var notesText = "note 1"
    var hasNotesBody = true
    var exportWrites = true
    var settings: [String: AEValue] = [:]
    /// Instead of the normal reply, by event name.
    var responses: [String: FakeResponse] = [:]
    /// `run slide show` starts on this slide instead of the one that was set.
    var startsOn: Int?

    let displays = [
        DisplayInfo(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900)),
        DisplayInfo(id: 2, bounds: CGRect(x: 1440, y: 0, width: 1920, height: 1080)),
    ]
    var screen: [WindowInfo] = [window(10, CGRect(x: 100, y: 100, width: 800, height: 600), display: 1)]
    var frontmost = FrontmostApp(pid: 1, name: "Finder")

    var output: [String] = []
    var records: [LogRecord] = []
    var opened: [URL] = []
    var onLook: (() -> Void)?

    private(set) var sender: FakeSender!

    init() {
        sender = FakeSender { [unowned self] event in respond(event) }
    }

    static func window(_ id: Int, _ bounds: CGRect, display: UInt32) -> WindowInfo {
        WindowInfo(id: id, pid: fakePID, layer: 0, bounds: bounds, displayID: display)
    }

    func session(override: Duration? = .milliseconds(20)) -> Session {
        var environment = Environment(
            sender: sender,
            appPID: { [unowned self] in running ? fakePID : nil },
            appVersion: { "16.114.1" },
            windows: { [unowned self] _ in
                onLook?()
                return screen
            },
            displays: { [unowned self] in displays },
            frontmost: { [unowned self] in frontmost },
            openFile: { [unowned self] file in
                opened.append(file)
                running = true
                presentations = 1
                screen.append(Self.window(11, CGRect(x: 0, y: 0, width: 900, height: 700), display: 1))
            },
            output: { [unowned self] in output.append($0) },
            log: { [unowned self] in records.append($0) })
        environment.effectTimeout = .milliseconds(30)
        environment.poll = .milliseconds(2)
        environment.watchInterval = .milliseconds(5)
        return Session(environment: environment, override: override)
    }

    @discardableResult
    func run(_ command: Command, runs: URL = URL(filePath: "/nonexistent")) -> Int32 {
        session().run(command, runs: runs)
    }

    func startShow(on number: Int = 1) {
        showRunning = true
        slide = number
        screen.append(Self.window(20, displays[0].bounds, display: 1))
    }

    private func endShow() {
        showRunning = false
        screen.removeAll { $0.id == 20 }
    }

    /// How often a command was sent.
    func count(_ command: String) -> Int {
        sender.sent.filter { $0.eventClass + $0.eventID == Sdef.commands[command] }.count
    }

    var printed: String { output.joined(separator: "\n") }

    /// The verdict a subcommand last gave a row.
    func verdict(_ row: String, _ command: String) -> Verdict? {
        records.last { $0.row == row && $0.command == command && $0.verdict != nil }?.verdict
    }

    func note(_ row: String, _ command: String) -> String {
        records.last { $0.row == row && $0.command == command && $0.verdict != nil }?.details["note"] ?? ""
    }

    // MARK: - Events

    private let noSuchObject = FakeResponse.fail(AEFailure(code: -1728))

    private func respond(_ event: AppleEvent) -> FakeResponse {
        guard running else { return .fail(AEFailure(code: -600)) }
        if let response = responses[event.name] { return response }
        guard case .object(let direct) = event.direct else { return noSuchObject }
        switch event.eventClass + event.eventID {
        case Sdef.commands["count"]: return count(event, in: direct)
        case Sdef.commands["get"]: return get(direct)
        case Sdef.commands["set"]:
            guard case .property(let code, _) = direct, let value = event.params["data"] else { return noSuchObject }
            settings[code] = value
            if code == Sdef.properties["bounds"], direct == Sdef.property("bounds", of: Sdef.showWindow),
               case .list(let edges) = value, case .int(let left) = edges[0],
               let index = screen.firstIndex(where: { $0.id == 20 }),
               let display = displays.first(where: { Int($0.bounds.minX) == left }) {
                screen[index] = Self.window(20, display.bounds, display: display.id)
            }
            return .reply(.none)
        case Sdef.commands["run slide show"] where direct == Sdef.settings:
            var from = 1
            if case .int(let number) = settings[Sdef.properties["starting slide"]!] { from = number }
            startShow(on: startsOn ?? from)
            return .reply(.object(Sdef.showWindow))
        case Sdef.commands["go to next slide"] where direct == Sdef.showView && showRunning:
            if let left = builds[slide], left > 0 {
                builds[slide] = left - 1
            } else if slide < slides {
                slide += 1
            } else if ending == .closesWindow {
                endShow()
            } else if ending == .stateDone {
                state = Sdef.values["slide show state done"]!
            }
            return .reply(.none)
        case Sdef.commands["go to previous slide"] where direct == Sdef.showView && showRunning:
            slide = max(1, slide - 1)
            return .reply(.none)
        case Sdef.commands["go to last slide"] where direct == Sdef.showView && showRunning:
            slide = slides
            return .reply(.none)
        case Sdef.commands["go to slide"] where showRunning:
            guard case .int(let number) = event.params["#SLd"] else { return noSuchObject }
            if gotoViews.contains(direct) { slide = number }
            return .reply(.none)
        case Sdef.commands["exit slide show"] where direct == Sdef.showView && showRunning:
            endShow()
            return .reply(.none)
        case Sdef.commands["save"] where direct == Sdef.presentation:
            guard case .file(let target) = event.params["kfil"], case .enumCode(let format) = event.params["fltp"]
            else { return noSuchObject }
            if exportWrites { write(target, as: format) }
            return .reply(.none)
        default:
            return noSuchObject
        }
    }

    private func count(_ event: AppleEvent, in container: ObjectSpecifier) -> FakeResponse {
        guard case .type(let cls) = event.params["kocl"] else { return noSuchObject }
        switch (cls, container) {
        case (Sdef.classes["presentation"], .application): return .reply(.int(presentations))
        case (Sdef.classes["slide show window"], .application): return .reply(.int(showRunning ? 1 : 0))
        case (Sdef.classes["slide"], Sdef.presentation): return .reply(.int(slides))
        case (Sdef.classes["place holder"], _): return .reply(.int(2))
        default: return noSuchObject
        }
    }

    private func get(_ object: ObjectSpecifier) -> FakeResponse {
        guard case .property(let code, let owner) = object else { return noSuchObject }
        func reply(_ property: String, of expected: ObjectSpecifier, _ value: AEValue) -> FakeResponse? {
            code == Sdef.properties[property] && owner == expected ? .reply(value) : nil
        }
        if let answer = reply("Version", of: .application, .text("16.114.1")) { return answer }
        for property in ["show with presenter", "show type", "range type", "starting slide", "ending slide"] {
            if let answer = reply(property, of: Sdef.settings, settings[code] ?? .none) { return answer }
        }
        // Notes: the second placeholder is the body.
        for index in 1...2 {
            for number in 1...slides {
                let holder = Sdef.placeHolder(index, ofSlide: number)
                let isBody = index == 2 && hasNotesBody
                if let answer = reply(
                    "placeholder type", of: holder,
                    .enumCode(isBody ? Sdef.values["placeholder type body placeholder"]! : "0x00db0001")) {
                    return answer
                }
                let range = Sdef.property("text range", of: Sdef.property("text frame", of: holder))
                if isBody, let answer = reply("content", of: range, .text(notesText)) { return answer }
            }
        }
        guard showRunning else { return noSuchObject }
        return reply("slide state", of: Sdef.showView, .enumCode(state))
            ?? reply("current show position", of: Sdef.showView, .int(slide))
            ?? reply("slide index", of: Sdef.currentSlide, .int(slide))
            ?? reply("slide number", of: Sdef.currentSlide, .int(slide))
            ?? reply("print steps", of: Sdef.currentSlide, .int(1 + (builds[slide] ?? 0)))
            ?? reply("slide elapsed time", of: Sdef.showView, .real(1.5))
            ?? reply("presentation elapsed time", of: Sdef.showView, .real(9))
            ?? reply("is full screen", of: Sdef.showWindow, .bool(true))
            ?? noSuchObject
    }

    private func write(_ target: URL, as format: String) {
        if format == Sdef.values["save as PDF"] {
            var box = CGRect(x: 0, y: 0, width: 720, height: 405)
            let context = CGContext(target as CFURL, mediaBox: &box, nil)!
            context.beginPDFPage(nil)
            context.endPDFPage()
            context.closePDF()
        } else {
            // A 1 x 1 PNG.
            let encoded = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ"
                + "AAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
            let png = Data(base64Encoded: encoded)!
            try! FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for name in ["Slide1.png", "Slide2.png"] { try! png.write(to: target.appending(path: name)) }
        }
    }
}
