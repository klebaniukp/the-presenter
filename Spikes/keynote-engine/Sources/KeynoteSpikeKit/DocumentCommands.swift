import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

/// How long `probe --ask` waits, since the owner has to answer the prompt.
private let promptTimeout: Duration = .seconds(120)

extension Session {
    func probe(ask: Bool) throws -> Int32 {
        let app = env.app()
        say("Keynote version: \(app.version ?? "unknown")")
        say("Running: \(app.pid.map { "yes (pid \($0))" } ?? "no")")
        guard app.pid != nil else {
            say("Consent: unknown, Keynote is not running. Open it by hand with no document, then probe again.")
            record("probe", row: "0", note: "Keynote was not running")
            return ExitCode.failed
        }
        let sender = ask ? env.askingSender : env.sender
        let measured = sender.measure(Keynote.version, timeout: timeout(ask ? promptTimeout : DefaultTimeout.command))
        switch measured.result {
        case .success:
            say("Consent: granted.")
            say("Note which app the permission prompt named (see Privacy & Security > Automation).")
            record(
                "probe", row: "0", verdict: .ask, measured: measured,
                note: "consent granted; write down which app macOS named")
            return ExitCode.done
        case .failure(let failure):
            say("Consent: \(failure.message) (\(failure.code)).")
            record(
                "probe", row: "0", verdict: failure.kind == .notPermitted ? .no : nil, measured: measured,
                note: failure.tableNote)
            if failure.isPermission { throw Halt.permission(failure) }
            return ExitCode.failed
        }
    }

    func open(deck: URL) throws -> Int32 {
        let wasRunning = env.app().pid != nil
        if wasRunning {
            let documents = try documentCount()
            guard documents == 0 else {
                throw Halt(message: "\(documents) document(s) already open in Keynote. Close them by hand first.")
            }
        } else {
            say("Keynote is not running; this launches it.")
        }
        let focusBefore = env.frontmost()
        let windowsBefore = windows()
        let sentAt = ContinuousClock.now
        do {
            try env.openDeck(deck)
        } catch {
            record("open", row: "1", verdict: .no, file: deck, note: "macOS could not open the file in Keynote")
            throw Halt(message: "Could not open \(deck.lastPathComponent): \(error.localizedDescription)")
        }

        var documents = 0
        var denied: AEFailure?
        let lag = waitUntil(since: sentAt, poll: timings.poll, timeout: timeout(timings.open)) {
            guard env.app().pid != nil else { return false }
            switch env.sender.measure(Keynote.documentCount, timeout: timeout(DefaultTimeout.command)).result {
            case .success(let value): documents = value.intValue ?? 0
            case .failure(let failure) where failure.isPermission: denied = failure
            case .failure: break  // Keynote may still be launching
            }
            return documents > 0 || denied != nil
        }
        if let denied { throw Halt.permission(denied) }

        let newWindows = newWindows(since: Set(windowsBefore.map(\.id)))
        newWindows.forEach { say("New \(describe($0))") }
        guard let lag else {
            let note = "no document listed; \(newWindows.count) new window(s), a dialog?"
            record("open", row: "1", verdict: .no, file: deck, note: note)
            record("open: nothing listed", row: "12", verdict: .ask, file: deck, note: note)
            say("No document listed within \(timeout(timings.open).ms). Is a dialog on screen?")
            return ExitCode.failed
        }
        let name = peek(Keynote.documentName)?.textValue
        let stem = deck.deletingPathExtension().lastPathComponent
        let isOurs = name == stem || name == deck.lastPathComponent
        say("Document listed after \(lag.ms): \(name ?? "name unreadable")")
        record(
            "open", row: "1", verdict: isOurs ? .works : .ask, effectLag: lag, file: deck,
            note: "listed; \(newWindows.count) new window(s)\(wasRunning ? "" : "; Keynote was launched")"
                + (isOurs ? "" : "; the listed name differs from the file"))
        recordFocus("open", before: focusBefore, effectSeen: true)
        say("Did Keynote jump to the front? Did a dialog appear?")
        return ExitCode.done
    }

    func status() throws -> Int32 {
        try requireRunning()
        var seen: [String: String] = [:]
        func read(_ label: String, _ event: AppleEvent, row: String? = nil) throws {
            let measured = try send(event)
            switch measured.result {
            case .success(let value):
                seen[label] = value.shown
                say("\(label): \(value.shown)  (\(measured.sample.reply.ms))")
                record(event.name, row: row, measured: measured)
            case .failure(let failure):
                say("\(label): \(failure.message) (\(failure.code))  (\(measured.sample.reply.ms))")
                record(event.name, row: row, measured: measured)
                // Only an unknown or missing property is worth reading past.
                guard failure.kind == .other else {
                    throw Halt(message: "Stopped at \(label): \(failure.message).")
                }
            }
        }

        try read("documents", Keynote.documentCount)
        let hasDocument = seen["documents"] != "0"
        if hasDocument {
            try read("document name", Keynote.documentName)
            try read("slide count", Keynote.slideCount, row: "5")
            try read("slide number", Keynote.slideNumber, row: "5")
            try read("current slide skipped", Keynote.currentSlideSkipped)
        }
        try read("playing", Keynote.playing)
        try read("slide switcher visible", Keynote.switcherVisible)
        try read("frozen", Keynote.frozen)
        if hasDocument {
            try read("auto play", Keynote.autoPlay)
            try read("auto loop", Keynote.autoLoop)
            try read("auto restart", Keynote.autoRestart)
        }
        windows().forEach { say(describe($0)) }

        let summary = ["slide number", "slide count", "playing", "auto play", "auto loop", "auto restart"]
            .compactMap { label in seen[label].map { "\(label) \($0)" } }
            .joined(separator: ", ")
        if seen["slide number"] != nil || seen["slide count"] != nil {
            record("status", row: "5", verdict: .ask, note: "\(summary); compare with the screen")
        }
        return ExitCode.done
    }

    func notes(slide requested: Int?) throws -> Int32 {
        let slides = try requireDocument()
        guard slides > 0 else {
            say("The deck has 0 slides.")
            return ExitCode.done
        }
        guard let slide = try requested ?? require(Keynote.slideNumber).intValue else {
            throw Halt(message: "The current slide cannot be read. Use `notes N`.")
        }
        guard slide <= slides else { throw Halt(message: "Slide \(slide) of \(slides) does not exist.") }

        let measured = try send(Keynote.notes(slide: slide))
        switch measured.result {
        case .success(let value):
            guard let text = value == AEValue.none ? "" : value.textValue else {
                record(
                    "notes", row: "7", verdict: .ask, measured: measured,
                    note: "the reply was not plain text")
                say("The reply was not plain text: \(value.shown).")
                return ExitCode.failed
            }
            let start = text.prefix(40).split(whereSeparator: \.isNewline).joined(separator: " ")
            say("Slide \(slide) notes: \(text.count) characters: \(start)")
            // The notes themselves are not logged: they may come from a speaker's deck.
            record(
                "notes", row: "7", verdict: .works, measured: measured,
                note: "slide \(slide): \(text.count) characters")
            return ExitCode.done
        case .failure(let failure):
            record("notes", row: "7", verdict: failure.verdict, measured: measured, note: failure.tableNote)
            say("Could not read the notes: \(failure.message) (\(failure.code)).")
            return ExitCode.failed
        }
    }

    func freeze(on: Bool) throws -> Int32 {
        try requireRunning()
        let measured = try send(Keynote.setFrozen(on))
        if case .failure(let failure) = measured.result {
            record("set frozen", row: nil, verdict: failure.verdict, measured: measured, note: failure.tableNote)
            say("Could not set frozen: \(failure.message) (\(failure.code)).")
            return ExitCode.failed
        }
        let now = peek(Keynote.frozen)?.shown ?? "unreadable"
        record("set frozen", row: nil, verdict: .ask, measured: measured, note: "set \(on), reads \(now)")
        say("Reply in \(measured.sample.reply.ms); frozen now reads \(now). Does the output hold still?")
        return ExitCode.done
    }
}
