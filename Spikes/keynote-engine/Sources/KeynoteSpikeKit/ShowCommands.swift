import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

extension Session {
    func start(from slide: Int) throws -> Int32 {
        let slides = try requireDocument()
        guard slide <= slides else { throw Halt(message: "Slide \(slide) of \(slides) does not exist.") }
        guard isPlaying() != true else {
            throw Halt(message: "A slideshow is already playing. Run `keynote-spike stop` first.")
        }
        let slideBefore = slideNumber()
        let idsBefore = Set(windows().map(\.id))
        let focusBefore = env.frontmost()

        let measured = try send(Keynote.start(from: slide), DefaultTimeout.openOrStart)
        if case .failure(let failure) = measured.result {
            record("start", row: "2", verdict: failure.verdict, measured: measured, note: failure.tableNote)
            say("Start failed: \(failure.message) (\(failure.code)).")
            if failure.kind == .timeout { say("Slide now: \(slideNumber().map(String.init) ?? "unreadable").") }
            return ExitCode.failed
        }

        var windowLag, positionLag, playingLag: Duration?
        _ = waitUntil(since: measured.sentAt, poll: timings.poll, timeout: timings.showStart) {
            if windowLag == nil, !newWindows(since: idsBefore).isEmpty { windowLag = .now - measured.sentAt }
            if positionLag == nil, slideNumber() == slide { positionLag = .now - measured.sentAt }
            if playingLag == nil, isPlaying() == true { playingLag = .now - measured.sentAt }
            return windowLag != nil && positionLag != nil && playingLag != nil
        }
        let new = newWindows(since: idsBefore)
        let show = largest(new)

        func lag(_ lag: Duration?) -> String { lag?.ms ?? "not seen" }
        say("Reply \(measured.sample.reply.ms); show window \(lag(windowLag)); "
            + "slide \(slide) read \(lag(positionLag)); playing \(lag(playingLag)).")
        new.forEach { say("New \(describe($0))") }

        // A position that was already right before the start proves nothing.
        let proven = windowLag != nil && positionLag != nil && slideBefore != slide
        record(
            "start", row: "2", verdict: proven ? .works : .ask, measured: measured, effectLag: positionLag,
            note: "from slide \(slide), saved position \(slideBefore.map(String.init) ?? "unreadable"), "
                + "slide read \(lag(positionLag)); is slide \(slide) on screen?")
        record(
            "start: show window", row: "3", verdict: .ask, effectLag: windowLag,
            note: show.map { "show window on \(describe(display: $0.displayID)); presenter view is a visual check" }
                ?? "no new window seen")
        if let positionLag, slideBefore != slide {
            record("position after start", row: "5", effectLag: positionLag)
        }
        recordFocus("start", before: focusBefore, effectSeen: windowLag != nil || playingLag != nil)
        say("Is slide \(slide) showing? On which display? Is there a presenter view?")
        return ExitCode.done
    }

    /// `next` and `previous`: one event per press, each timed to the change of slide number.
    func press(_ event: AppleEvent, _ presses: Presses) throws -> Int32 {
        try requireDocument()
        var show = try runningShow(event.name)
        let focusBefore = env.frontmost()
        var moved = false
        for press in 1...presses.count {
            // The show may have been ended by hand since the last press.
            if press > 1, let sign = signOfEnd(&show) {
                let note = "the show ended after press \(press - 1) (\(sign))"
                record(event.name, row: "4", verdict: .ask, note: note)
                say("Stopping: \(note). Press \(press) and later are not sent.")
                break
            }
            let before = slideNumber()
            let measured = try send(event)
            if case .failure(let failure) = measured.result {
                reportFailedPress(event, press, measured, failure)
                return ExitCode.failed
            }
            var lag: Duration?
            var after = before
            if let before {
                lag = waitUntil(since: measured.sentAt, poll: timings.poll, timeout: timings.effect) {
                    after = slideNumber()
                    return after != nil && after != before
                }
            }
            // The slide number can go back to the editor's before the show is seen to close, so a
            // change is a lag only if the show is still there a moment later.
            var sign: String?
            _ = waitUntil(poll: timings.poll, timeout: lag == nil ? .zero : timings.afterEnd) {
                sign = signOfEnd(&show)
                return sign != nil
            }
            let slides = "slide \(before.map(String.init) ?? "?") to \(after.map(String.init) ?? "?")"
            let question = "did each press take one build or slide?"
            if let sign {
                moved = true
                say("Press \(press): reply \(measured.sample.reply.ms). The show ended after press \(press) "
                    + "(\(sign)). Stopping; \(presses.count - press) press(es) not sent.")
                record(
                    event.name, row: "4", verdict: .ask, measured: measured,
                    note: "\(question) The show ended after press \(press)", details: ["slides": slides])
                break
            }
            if let lag {
                moved = true
                say("Press \(press): reply \(measured.sample.reply.ms), \(slides) after \(lag.ms).")
                record("position after \(event.name)", row: "5", effectLag: lag)
            } else if before == nil {
                say("Press \(press): reply \(measured.sample.reply.ms), the slide number cannot be read.")
            } else {
                say("Press \(press): reply \(measured.sample.reply.ms), same slide \(before ?? 0), "
                    + "no change within \(timings.effect.ms). A build? Check the screen.")
            }
            record(
                event.name, row: "4", verdict: .ask, measured: measured, effectLag: lag,
                note: question, details: ["slides": slides])
            if press < presses.count {
                let wait = measured.sentAt + presses.every - .now
                if wait > .zero { env.pause(wait) }
            }
        }
        recordFocus(event.name, before: focusBefore, effectSeen: moved)
        return ExitCode.done
    }

    /// What says that a show is running, taken before the first press of a series.
    private struct RunningShow {
        var playingSeen: Bool
        /// The windows taken to be the show's.
        let windows: Set<Int>
    }

    /// Refuses when no show is playing. The show's windows are those covering a whole display,
    /// or the largest one when none does.
    private func runningShow(_ command: String) throws -> RunningShow {
        let playingSeen = try requireShow(command)
        var show = coveringWindows()
        if show.isEmpty { show = largest(windows()).map { [$0] } ?? [] }
        return RunningShow(playingSeen: playingSeen, windows: Set(show.map(\.id)))
    }

    /// Why the show counts as over, or nil while nothing says so.
    private func signOfEnd(_ show: inout RunningShow) -> String? {
        if env.app().pid == nil { return "Keynote quit" }
        if !show.windows.isEmpty, show.windows.isDisjoint(with: windows().map(\.id)) {
            return "the show window is gone"
        }
        switch isPlaying() {
        case true?: show.playingSeen = true
        case false? where show.playingSeen: return "`playing` turned false"
        default: break
        }
        return nil
    }

    private func reportFailedPress(_ event: AppleEvent, _ press: Int, _ measured: Measured, _ failure: AEFailure) {
        record(
            event.name, row: "4", verdict: failure.verdict, measured: measured,
            note: "press \(press): \(failure.tableNote)")
        say("Press \(press): \(failure.message) (\(failure.code)). Stopping; nothing is sent again.")
        if failure.kind == .timeout { say("Slide now: \(slideNumber().map(String.init) ?? "unreadable").") }
    }

    /// Sends the presses back to back, with only a look at the show between them, then waits for the
    /// slide number to stop changing.
    func burst(count: Int, via: Via) throws -> Int32 {
        try requireDocument()
        var event = Keynote.showNext(via: via)
        event.name = "burst \(event.name)"
        var show = try runningShow(event.name)
        let before = slideNumber()
        let focusBefore = env.frontmost()

        var sent: [Measured] = []
        var endSign: String?
        let baseline = windows()
        for press in 1...count {
            if press > 1, let sign = signOfEnd(&show) {
                endSign = sign
                break
            }
            let measured = try send(event, baseline: baseline)
            sent.append(measured)
            if case .failure = measured.result { break }
        }
        for measured in sent.dropLast() {
            record(event.name, row: "4", verdict: .ask, measured: measured)
        }
        if let last = sent.last, case .failure(let failure) = last.result {
            reportFailedPress(event, sent.count, last, failure)
            return ExitCode.failed
        }

        let start = sent[0].sentAt
        var after = slideNumber()
        var changedAt = ContinuousClock.now
        _ = waitUntil(since: start, poll: timings.poll, timeout: timings.settleLimit) {
            let now = slideNumber()
            if now != after { (after, changedAt) = (now, .now) }
            return .now - changedAt >= timings.settle
        }
        let slides = "slide \(before.map(String.init) ?? "?") to \(after.map(String.init) ?? "?")"
        let replies = Stats(sent.map(\.sample))
        say("\(sent.count) presses, replies \(replies.summary). Settled: \(slides).")
        endSign = endSign ?? signOfEnd(&show)
        let note: String
        if let endSign {
            note = "\(sent.count) of \(count) presses sent; the show ended after press \(sent.count) (\(endSign))"
            say("\(note). Start further from the end to count the presses.")
        } else {
            note = "\(count) presses without pauses, \(slides); were all honoured?"
            say("Count on screen: were all \(count) presses honoured?")
        }
        record(event.name, row: "4", verdict: .ask, measured: sent.last, note: note)
        recordFocus(event.name, before: focusBefore, effectSeen: after != before || endSign != nil)
        return ExitCode.done
    }

    func goTo(slide target: Int) throws -> Int32 {
        let slides = try requireDocument()
        guard target <= slides else { throw Halt(message: "Slide \(target) of \(slides) does not exist.") }
        try requireShow("goto")
        guard slideNumber() != target else {
            throw Halt(message: "Already on slide \(target); pick another one.")
        }

        // First the hidden `show` command.
        let jump = try send(Keynote.show(slide: target))
        switch jump.result {
        case .success:
            if let lag = waitUntil(since: jump.sentAt, poll: timings.poll, timeout: timings.effect, {
                slideNumber() == target
            }) {
                // `current slide` is the selected slide, which may not be what the audience sees.
                record(
                    "show", row: "6", verdict: .ask, measured: jump, effectLag: lag,
                    note: "`current slide` read \(target); is it on the audience screen, with nothing extra?")
                say("`show`: `current slide` reads \(target) after \(lag.ms). Is slide \(target) on screen?")
                return ExitCode.done
            }
            record(
                "show", row: "6", verdict: .ask, measured: jump,
                note: "reply, but `current slide` did not read \(target); did the screen change?")
            say("`show` replied, but `current slide` is not \(target). Did the screen change?")
        case .failure(let failure):
            record("show", row: "6", verdict: failure.verdict, measured: jump, note: failure.tableNote)
            say("`show` failed: \(failure.message) (\(failure.code)).")
            // The app may still execute it, so no second way of jumping is tried on top.
            if failure.kind != .other { return ExitCode.failed }
        }
        return try goToBySwitcher(slide: target)
    }

    private func goToBySwitcher(slide target: Int) throws -> Int32 {
        guard let current = slideNumber() else {
            say("The slide number cannot be read, so the slide switcher cannot be steered.")
            return ExitCode.failed
        }
        guard current != target else {
            say("The slide number reads \(target) now; no switcher needed. Check the screen.")
            return ExitCode.done
        }
        let step = target > current ? Keynote.switcherForward : Keynote.switcherBackward
        // Counts in file order: a skipped slide in between may make it overshoot.
        let events = [Keynote.showSwitcher]
            + Array(repeating: step, count: abs(target - current))
            + [Keynote.acceptSwitcher]
        var last: Measured?
        for (index, event) in events.enumerated() {
            let measured = try send(event)
            last = measured
            guard case .failure(let failure) = measured.result else { continue }
            record(
                "slide switcher", row: "6", verdict: failure.verdict, measured: measured, note: failure.tableNote)
            say("\(event.name) failed: \(failure.message) (\(failure.code)).")
            // Do not leave the switcher in front of the audience. A timed-out `show slide switcher`
            // may still run, so it needs the cancel too.
            if index > 0 || failure.kind == .timeout { _ = try send(Keynote.cancelSwitcher) }
            return ExitCode.failed
        }
        let lag = waitUntil(since: last?.sentAt ?? .now, poll: timings.poll, timeout: timings.effect) {
            slideNumber() == target
        }
        guard let lag else {
            let reached = slideNumber().map(String.init) ?? "unreadable"
            record(
                "slide switcher", row: "6", verdict: .ask, measured: last,
                note: "aimed for slide \(target), reads \(reached)")
            say("The switcher did not reach slide \(target); slide number reads \(reached).")
            return ExitCode.failed
        }
        record(
            "slide switcher", row: "6", verdict: .ask, measured: last, effectLag: lag,
            note: "`current slide` read \(target); is it on the audience screen, and was the switcher visible?")
        say("Slide switcher: `current slide` reads \(target) after \(lag.ms). "
            + "Is slide \(target) on screen, and was the switcher visible?")
        return ExitCode.done
    }

    func stop(via: Via) throws -> Int32 {
        try requireDocument()
        let wasPlaying = isPlaying()
        let idsBefore = Set(windows().map(\.id))
        let focusBefore = env.frontmost()

        let event = Keynote.stop(via: via)
        let measured = try send(event)
        if case .failure(let failure) = measured.result {
            record(event.name, row: "8", verdict: failure.verdict, measured: measured, note: failure.tableNote)
            say("Stop failed: \(failure.message) (\(failure.code)).")
            return ExitCode.failed
        }
        var lag: Duration?
        if wasPlaying == true {
            lag = waitUntil(since: measured.sentAt, poll: timings.poll, timeout: timings.effect) {
                isPlaying() == false
            }
        }
        let gone = idsBefore.subtracting(windows().map(\.id)).count
        let note = wasPlaying != true ? "`playing` did not read true before the stop, \(gone) window(s) gone"
            : lag.map { "playing false after \($0.ms), \(gone) window(s) gone" }
                ?? "still playing after \(timings.effect.ms), \(gone) window(s) gone"
        say("Reply \(measured.sample.reply.ms); \(note).")
        record(event.name, row: "8", verdict: lag == nil ? .ask : .works, measured: measured, effectLag: lag, note: note)
        recordFocus(event.name, before: focusBefore, effectSeen: lag != nil)
        return ExitCode.done
    }
}
