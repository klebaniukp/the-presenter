import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

// probe, open, start, status

extension Session {
    func probe(ask: Bool) throws(CommandError) {
        print("PowerPoint version: \(environment.appVersion() ?? "unknown")")
        guard environment.appPID() != nil else {
            print("running: no")
            throw .failed("PowerPoint is not running; open it by hand first")
        }
        print("running: yes")
        // With --ask the owner has to answer the prompt before the reply comes.
        let measured = environment.sender.measure(PPT.version, timeout: timeout(ask ? .seconds(120) : .seconds(2)))
        environment.log(LogRecord(sample: measured.sample))
        switch measured.result {
        case .success:
            print("consent: granted (\(milliseconds(measured.sample.reply)))")
            verdict(
                RowID.permission, "probe", .ask,
                "consent granted; note which app the prompt and System Settings name")
        case .failure(let failure):
            print("consent: \(describe(failure))")
            guard failure.kind == .needsConsent || failure.kind == .notPermitted else {
                throw .event("PowerPoint did not answer", failure)
            }
            if ask { verdict(RowID.permission, "probe", .no, "consent not granted: \(brief(failure))") }
            throw .permission(failure)
        }
    }

    func open(_ deck: URL) throws(CommandError) {
        try recordingFailure(RowID.open, "open") { session throws(CommandError) in try session.openDeck(deck) }
    }

    private func openDeck(_ deck: URL) throws(CommandError) {
        switch try read(PPT.countPresentations) {
        case .success(.int(0)): break
        case .success(.int(let count)):
            throw .failed("PowerPoint has \(count) presentation(s) open; close them first")
        case .success(let value):
            print("count presentations: got \(value)")
            throw .failed("count presentations: unexpected reply")
        case .failure(let failure) where failure.kind == .notRunning: break  // open launches it
        case .failure(let failure): throw .event("count presentations", failure)
        }

        let windowsBefore = Set(windows().map(\.id))
        let opened = try focused { () throws(CommandError) -> (listed: Duration?, newWindows: [WindowInfo]) in
            let sentAt = ContinuousClock.now
            do {
                try environment.openFile(deck)
            } catch {
                // The system's text names the file: the table gets the code.
                let code = (error as NSError).code
                environment.log(
                    LogRecord(
                        command: "open", row: RowID.open, reply: ContinuousClock.now - sentAt,
                        failure: AEFailure(code: code), file: deck))
                verdict(RowID.open, "open", .no, "could not open (error \(code))", file: deck)
                throw .failed("could not open: \(error.localizedDescription)")
            }
            var refused: CommandError?
            let listed = waitUntil(
                since: sentAt, poll: environment.watchInterval, timeout: timeout(DefaultTimeout.openOrStart)
            ) {
                do throws(CommandError) {
                    return try int(PPT.countPresentations) ?? 0 > 0
                } catch {
                    refused = error
                    return true
                }
            }
            if let refused { throw refused }
            // Looked for before the focus is read again: a window may bring the app forward.
            return (listed, windows().filter { !windowsBefore.contains($0.id) })
        }
        let newWindows = opened.value.newWindows
        print("new windows: \(newWindows.count)")
        for window in newWindows { print("  " + windowLine(window)) }
        recordFocus("open", [(opened.focus, opened.value.listed != nil)])

        guard let listed = opened.value.listed else {
            let note = "not listed in time; \(newWindows.count) new window(s)"
            verdict(RowID.open, "open", newWindows.isEmpty ? .no : .caveat, note, file: deck)
            if !newWindows.isEmpty { verdict(RowID.dialogs, "open", .ask, "a dialog may be open: \(note)") }
            throw .failed("the document was \(note)")
        }
        print("document listed after \(milliseconds(listed))")
        verdict(
            RowID.open, "open", newWindows.count > 1 ? .ask : .works,
            newWindows.count > 1 ? "listed, \(newWindows.count) new windows: look for a dialog" : "listed",
            effectLag: listed, file: deck)
    }

    func start(from: Int, type: ShowType, moveTo: Int?) throws(CommandError) {
        try recordingFailure(RowID.start, "start") { session throws(CommandError) in
            try session.startShow(from: from, type: type, moveTo: moveTo)
        }
    }

    private func startShow(from: Int, type: ShowType, moveTo: Int?) throws(CommandError) {
        try requirePresentation()
        guard try requiredInt(PPT.countShowWindows) == 0 else {
            throw .failed("a slide show is already running; run stop first")
        }
        let total = try requiredInt(PPT.countSlides)
        guard total > 0 else {
            print("the deck has 0 slides; nothing to start")
            return
        }
        guard from <= total else { throw .failed("--from \(from) is past the last slide, \(total)") }

        let displays = environment.displays()
        for (index, display) in displays.enumerated() { print("display \(index + 1): \(rectangle(display.bounds))") }
        if let moveTo, moveTo > displays.count {
            throw .failed("--move-to \(moveTo): there are only \(displays.count) display(s)")
        }

        var notSet: [String] = []
        for event in PPT.showSetup(from: from, to: total, type: type) {
            guard let failure = try measure(event, failureRow: RowID.start).sample.failure else { continue }
            print("\(event.name): \(describe(failure))")
            // A hung or missing app: sending more would only queue up behind it.
            if failure.kind == .timeout || failure.kind == .notRunning {
                print("not repeated")
                throw .event(event.name, failure)
            }
            notSet.append(event.name)
        }

        let windowsBefore = Set(windows().map(\.id))
        var showWindow: WindowInfo?
        var windowLag: Duration?
        var positionLag: Duration?
        var shown: Int?
        let run = try focused { () throws(CommandError) -> Measured in
            let measured = try measure(PPT.runSlideShow, timeout: DefaultTimeout.openOrStart, row: RowID.start)
            if let failure = measured.sample.failure, failure.kind != .timeout {
                verdict(RowID.start, "start", .no, "run slide show: \(brief(failure))")
                throw .event("run slide show", failure)
            }
            _ = lag(since: measured.sentAt, within: environment.startTimeout) {
                if windowLag == nil {
                    // The show window is the largest one that appeared.
                    showWindow = windows().filter { !windowsBefore.contains($0.id) }
                        .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
                    if showWindow != nil { windowLag = ContinuousClock.now - measured.sentAt }
                }
                if positionLag == nil {
                    shown = try int(PPT.slideIndex)
                    if shown == from { positionLag = ContinuousClock.now - measured.sentAt }
                }
                // A show may reuse a window: once the slide is there, do not wait long for a new one.
                if let positionLag, ContinuousClock.now - measured.sentAt - positionLag > environment.effectTimeout {
                    return true
                }
                return windowLag != nil && positionLag != nil
            }
            return measured
        }
        let reply = run.value.sample.reply
        let none = "no change within \(environment.startTimeout)"
        print("reply: \(run.value.sample.failure.map(describe) ?? milliseconds(reply))")
        print("slide show window: \(windowLag.map(milliseconds) ?? none)")
        print("slide \(from) on screen: \(positionLag.map(milliseconds) ?? "\(none) (slide index \(text(shown)))")")
        record(lag: positionLag, row: RowID.position, command: "start")

        let landed = try place(showWindow, moveTo: moveTo, displays: displays, type: type)
        recordFocus("start", [(run.focus, windowLag != nil || positionLag != nil)])
        verdict(RowID.display, "start", landed.verdict, landed.note)

        var note = "from \(from): window \(windowLag.map(milliseconds) ?? "not seen"), "
        note += "position \(positionLag.map(milliseconds) ?? "not confirmed")"
        if !notSet.isEmpty { note += "; could not set: \(notSet.joined(separator: ", "))" }
        if positionLag != nil {
            verdict(RowID.start, "start", notSet.isEmpty && run.value.sample.failure == nil ? .works : .caveat, note)
        } else if let shown, shown != from {
            verdict(RowID.start, "start", .no, "asked for slide \(from), slide index is \(shown); \(note)")
            throw .failed("the show is on slide \(shown), not \(from)")
        } else {
            verdict(RowID.start, "start", .no, note)
            throw .failed("the show did not reach slide \(from)")
        }
    }

    /// Prints the display the show is on, after moving it if asked.
    private func place(
        _ window: WindowInfo?, moveTo: Int?, displays: [DisplayInfo], type: ShowType
    ) throws(CommandError) -> (verdict: Verdict, note: String) {
        func number(_ id: UInt32?) -> String {
            displays.firstIndex { $0.id == id }.map { "\($0 + 1) of \(displays.count)" } ?? "unknown"
        }
        var current = window
        var moved = ""
        var missed = false
        if let moveTo {
            let target = displays[moveTo - 1]
            let measured = try measure(PPT.setShowWindowBounds(target.bounds), row: RowID.display)
            let arrived = lag(since: measured.sentAt) {
                if let id = window?.id { current = windows().first { $0.id == id } }
                return current?.displayID == target.id
            }
            // Without a window to look at, the move is neither seen nor disproved.
            missed = arrived == nil && window != nil
            moved = arrived == nil ? "; move to display \(moveTo) not seen" : "; moved to display \(moveTo)"
            if let failure = measured.sample.failure {
                print("\(measured.sample.command): \(describe(failure))")
                moved += " (\(brief(failure)))"
            }
            print("move to display \(moveTo): \(arrived.map(milliseconds) ?? "not seen there")")
        }
        print("show is on display: \(number(current?.displayID))")
        let note = "\(type.rawValue) show on display \(number(current?.displayID))\(moved)"
        if missed { return (.no, note) }
        if current == nil { return (.caveat, "no show window seen; \(note)") }
        return (.ask, "\(note); check that there is no presenter view")
    }

    func status() throws(CommandError) {
        var values: [String: String] = [:]
        var failed: [String] = []
        var succeeded = 0
        var showWindows: Int?

        /// One read with its time. A property that fails does not stop the others.
        func show(
            _ event: AppleEvent, row: String? = nil, names: [String: String] = [:]
        ) throws(CommandError) {
            let label = String(event.name.drop { $0 != " " }.dropFirst())
            let measured = try measure(event, row: row)
            let value: String
            switch measured.result {
            case .success(let reply):
                succeeded += 1
                switch reply {
                case .int(let number): value = String(number)
                case .real(let number): value = String(format: "%.2f", number)
                case .bool(let flag): value = String(flag)
                case .text(let string): value = string
                case .enumCode(let code): value = names[code] ?? code
                default: value = "\(reply)"
                }
                values[label] = value
            case .failure(let failure):
                if failure.kind == .notRunning { throw .failed("PowerPoint is not running") }
                failed.append(label)
                value = describe(failure)
            }
            print("\(label): \(value) (\(milliseconds(measured.sample.reply)))")
        }

        try show(PPT.countPresentations)
        try show(PPT.countSlides)
        try show(PPT.countShowWindows)
        showWindows = values["slide show windows"].flatMap(Int.init)
        try show(PPT.slideState, names: PPT.stateNames)
        try show(PPT.currentShowPosition, row: RowID.position)
        try show(PPT.slideIndex, row: RowID.position)
        try show(PPT.slideNumber, row: RowID.position)
        try show(PPT.printSteps)
        try show(PPT.slideElapsedTime)
        try show(PPT.presentationElapsedTime)
        try show(PPT.isFullScreen)
        try show(PPT.showWithPresenter)
        try show(PPT.showType, names: PPT.showTypeNames)
        try show(PPT.rangeType, names: PPT.rangeTypeNames)
        try show(PPT.startingSlide)
        try show(PPT.endingSlide)

        guard succeeded > 0 else { throw .failed("nothing could be read") }
        guard let showWindows, showWindows > 0 else {
            print("no slide show is running")
            return
        }
        let position = "slide index \(values["slide index"] ?? "?"), show position "
            + "\(values["current show position"] ?? "?"), slide number \(values["slide number"] ?? "?") "
            + "of \(values["slides"] ?? "?") slides"
        let missing = ["slides", "current show position", "slide index", "slide number"].filter(failed.contains)
        let note = missing.isEmpty
            ? "\(position): compare with the screen"
            : "\(position); unreadable: \(missing.joined(separator: ", "))"
        verdict(RowID.position, "status", missing.isEmpty ? .ask : .caveat, note)
        if let steps = values["print steps"] {
            // One entry per slide, so that reading another slide does not replace it.
            verdict(RowID.clicks, "print steps, slide \(values["slide index"] ?? "?")", .ask, steps)
        }
    }

    func windowLine(_ window: WindowInfo) -> String {
        "window \(window.id), layer \(window.layer), \(rectangle(window.bounds)), "
            + "display \(window.displayID.map(String.init) ?? "none")"
    }

    func rectangle(_ bounds: CGRect) -> String {
        "\(Int(bounds.width)) x \(Int(bounds.height)) at \(Int(bounds.minX)),\(Int(bounds.minY))"
    }
}
