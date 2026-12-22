import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

private let maxEndPresses = 30

/// What `end-test` and `watch` compare from one sample to the next.
private struct Observation: Equatable {
    var running = true
    var replies = true
    var documents: Int?
    var playing: Bool?
    var slide: Int?
    var windows: [Int] = []

    var details: [String: String] {
        [
            "running": "\(running)", "replies": replies ? "yes" : "timed out",
            "documents": documents.map(String.init) ?? "?", "playing": playing.map { "\($0)" } ?? "?",
            "slide": slide.map(String.init) ?? "?", "windows": windows.map(String.init).joined(separator: ","),
        ]
    }

    var line: String {
        let fields = details
        return ["running", "replies", "documents", "playing", "slide", "windows"]
            .map { "\($0) \(fields[$0] ?? "?")" }.joined(separator: ", ")
    }
}

extension Session {
    /// Starts at the last slide that is not skipped, then sends Next until `playing` turns false or
    /// the show window disappears, or gives up.
    func endTest(via: Via) throws -> Int32 {
        let slides = try requireDocument()
        guard slides > 0 else {
            say("The deck has 0 slides; there is no show to end.")
            return ExitCode.done
        }
        var last = slides
        while last > 1, try require(Keynote.skipped(slide: last)).boolValue == true { last -= 1 }

        // A fresh start shows which window belongs to the show.
        if isPlaying() == true {
            _ = try require(Keynote.stop(via: .document))
            guard waitUntil(poll: timings.poll, timeout: timings.effect, { isPlaying() == false }) != nil else {
                throw Halt(message: "The running show did not stop. Press Escape in it and try again.")
            }
        }
        let idsBefore = Set(windows().map(\.id))
        say("Starting at slide \(last) of \(slides).")
        let started = try send(Keynote.start(from: last), DefaultTimeout.openOrStart)
        if case .failure(let failure) = started.result {
            record("end-test", row: "9", verdict: failure.verdict, measured: started, note: failure.tableNote)
            say("Start failed: \(failure.message) (\(failure.code)).")
            return ExitCode.failed
        }
        var show: WindowInfo?
        // `playing` is deprecated: a false from it means something only after it read true.
        var playingSeen = false
        _ = waitUntil(since: started.sentAt, poll: timings.poll, timeout: timings.showStart) {
            show = largest(newWindows(since: idsBefore))
            if isPlaying() == true { playingSeen = true }
            return show != nil && playingSeen
        }
        guard show != nil || playingSeen else {
            record("end-test", row: "9", verdict: .ask, note: "the show was not seen to start")
            throw Halt(message: "Neither a show window nor `playing` appeared; not pressing Next.")
        }
        say(show.map { "Show \(describe($0))" } ?? "No show window seen; only `playing` can tell the end.")
        if !playingSeen { say("`playing` has not read true; until it does, only the show window can tell the end.") }

        for press in 1...maxEndPresses {
            let measured = try send(Keynote.showNext(via: via))
            var failure: AEFailure?
            if case .failure(let error) = measured.result { failure = error }
            if let failure, failure.kind == .other {
                record("end-test", row: "9", verdict: .no, measured: measured, note: failure.tableNote)
                say("Press \(press): \(failure.message) (\(failure.code)).")
                return ExitCode.failed
            }
            let end = sampleEnd(of: show?.id, press: press, since: measured.sentAt, playingSeen: &playingSeen)
            // The window also disappears with a crash, which is not an end of show.
            if env.app().pid == nil {
                let note = "Keynote quit after press \(press) from slide \(last)"
                record("end-test", row: "9", verdict: .ask, measured: measured, note: note)
                say("\(note).")
                return ExitCode.failed
            }
            if end.ended {
                let state = end.state.map { "`playing` false after \($0.ms)" }
                    ?? "`playing` never read \(playingSeen ? "false" : "true")"
                let window = end.window.map { "show window gone after \($0.ms)" } ?? "show window still on screen"
                let note = "from slide \(last), ended after press \(press): \(state), \(window)"
                record(
                    "end-test", row: "9", verdict: .works, measured: measured,
                    effectLag: [end.state, end.window].compactMap { $0 }.min(), note: note)
                say("\(note).")
                say("What did the audience see after the last press, and for how long?")
                return ExitCode.done
            }
            if let failure {
                // Timeout or a vanished app: the outcome is unknown and nothing more is sent.
                record("end-test", row: "9", verdict: .ask, measured: measured, note: failure.tableNote)
                say("Press \(press): \(failure.message). Stopping; nothing is sent again.")
                return ExitCode.failed
            }
        }
        // With `playing` unusable and the window still there, the show may well have ended unseen.
        let unseen = playingSeen ? "" : "; `playing` never read true, so look at the screen"
        record(
            "end-test", row: "9", verdict: playingSeen ? .no : .ask,
            note: "from slide \(last), no end seen after \(maxEndPresses) presses\(unseen)")
        say("Gave up after \(maxEndPresses) presses. The show is left as it is; see `stop`.")
        return ExitCode.failed
    }

    /// Samples after one press: until the effect timeout, or a little past the first sign of the end.
    private func sampleEnd(
        of showWindow: Int?, press: Int, since sentAt: ContinuousClock.Instant, playingSeen: inout Bool
    ) -> (ended: Bool, state: Duration?, window: Duration?) {
        var deadline = sentAt + timings.effect
        var previous: Observation?
        var state, window: Duration?
        while true {
            let now = observe()
            let elapsed = ContinuousClock.now - sentAt
            if now != previous {
                say("  press \(press), \(elapsed.ms): \(now.line)")
                var details = now.details
                details["press"] = "\(press)"
                details["milliseconds"] = "\(Int(elapsed.milliseconds))"
                record("end-test sample", row: "9", details: details)
                previous = now
            }
            let wasSeen = state != nil || window != nil
            if now.playing == true { playingSeen = true }
            if playingSeen, state == nil, now.playing == false { state = elapsed }
            if window == nil, let showWindow, !now.windows.contains(showWindow) { window = elapsed }
            if !wasSeen, state != nil || window != nil { deadline = .now + timings.afterEnd }
            guard ContinuousClock.now < deadline else { break }
            Thread.sleep(forTimeInterval: timings.poll.seconds)
        }
        return (state != nil || window != nil, state, window)
    }

    /// One sample of the windows and, while Keynote runs and replies, its state.
    private func observe() -> Observation {
        var now = Observation()
        guard env.app().pid != nil else {
            now.running = false
            return now
        }
        now.windows = windows().map(\.id).sorted()
        // After one timeout the other reads would only wait for the same dialog.
        func read(_ event: AppleEvent) -> AEValue? {
            guard now.replies else { return nil }
            switch env.sender.measure(event, timeout: timeout(DefaultTimeout.command)).result {
            case .success(let value): return value
            case .failure(let failure):
                if failure.kind == .timeout { now.replies = false }
                return nil
            }
        }
        now.documents = read(Keynote.documentCount)?.intValue
        now.playing = read(Keynote.playing)?.boolValue
        if now.documents != 0 { now.slide = read(Keynote.slideNumber)?.intValue }
        return now
    }

    /// For dialogs and crashes: prints every change until the time is up. Keynote need not be running.
    func watch(seconds: Int) throws -> Int32 {
        // Consent is checked once, so that the loop is not a column of unreadable values.
        if env.app().pid != nil { _ = try send(Keynote.documentCount) }
        let start = ContinuousClock.now
        let deadline = start + .seconds(seconds)
        var previous: Observation?
        var changes = 0
        var silences = 0
        while ContinuousClock.now < deadline {
            let now = observe()
            let elapsed = ContinuousClock.now - start
            if now != previous {
                say("\(elapsed.ms): \(now.line)")
                var details = now.details
                details["milliseconds"] = "\(Int(elapsed.milliseconds))"
                record("watch change", row: nil, details: details)
                if let previous {
                    changes += 1
                    if previous.replies, !now.replies { silences += 1 }
                    if previous.running, !now.running {
                        record("watch: app gone", row: "9", verdict: .ask, note: "Keynote quit, noticed by watch")
                    } else if previous.playing == true, now.playing == false {
                        record("watch: show ended", row: "9", verdict: .ask, note: "`playing` turned false")
                    }
                }
                previous = now
            }
            Thread.sleep(forTimeInterval: timings.watchPoll.seconds)
        }
        let note = "\(changes) change(s) in \(seconds) s, replies stopped \(silences) time(s)"
        record("watch", row: "12", verdict: .ask, note: note)
        say("\(note).")
        return ExitCode.done
    }
}
