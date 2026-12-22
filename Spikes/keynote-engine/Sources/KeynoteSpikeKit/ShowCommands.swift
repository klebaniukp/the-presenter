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
            record("start", row: "2", verdict: failure.verdict, measured: measured, note: failure.message)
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
        let show = new.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }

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
        let focusBefore = env.frontmost()
        var moved = false
        for press in 1...presses.count {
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
            let slides = "slide \(before.map(String.init) ?? "?") to \(after.map(String.init) ?? "?")"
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
                note: "did each press take one build or slide?",
                details: ["slides": slides])
            if press < presses.count {
                let wait = measured.sentAt + presses.every - .now
                if wait > .zero { env.pause(wait) }
            }
        }
        recordFocus(event.name, before: focusBefore, effectSeen: moved)
        return ExitCode.done
    }

    private func reportFailedPress(_ event: AppleEvent, _ press: Int, _ measured: Measured, _ failure: AEFailure) {
        record(
            event.name, row: "4", verdict: failure.verdict, measured: measured,
            note: "press \(press): \(failure.message)")
        say("Press \(press): \(failure.message) (\(failure.code)). Stopping; nothing is sent again.")
        if failure.kind == .timeout { say("Slide now: \(slideNumber().map(String.init) ?? "unreadable").") }
    }

    /// Sends the presses back to back, then waits for the slide number to stop changing.
    func burst(count: Int, via: Via) throws -> Int32 {
        try requireDocument()
        var event = Keynote.showNext(via: via)
        event.name = "burst \(event.name)"
        let before = slideNumber()
        let focusBefore = env.frontmost()

        var sent: [Measured] = []
        let baseline = windows()
        for _ in 1...count {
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
        say("\(count) presses, replies \(replies.summary). Settled: \(slides).")
        say("Count on screen: were all \(count) presses honoured?")
        record(
            event.name, row: "4", verdict: .ask, measured: sent.last,
            note: "\(count) presses without pauses, \(slides); were all honoured?")
        recordFocus(event.name, before: focusBefore, effectSeen: after != before)
        return ExitCode.done
    }

    func goTo(slide target: Int) throws -> Int32 {
        let slides = try requireDocument()
        guard target <= slides else { throw Halt(message: "Slide \(target) of \(slides) does not exist.") }
        try requireShow()
        guard slideNumber() != target else {
            throw Halt(message: "Already on slide \(target); pick another one.")
        }

        // First the hidden `show` command.
        var showDidNotMove = false
        let jump = try send(Keynote.show(slide: target))
        switch jump.result {
        case .success:
            if let lag = waitUntil(since: jump.sentAt, poll: timings.poll, timeout: timings.effect, {
                slideNumber() == target
            }) {
                record(
                    "show", row: "6", verdict: .works, measured: jump, effectLag: lag,
                    note: "`show` reached slide \(target); anything extra on screen?")
                say("Worked: `show`, slide \(target) after \(lag.ms). Is it on screen?")
                return ExitCode.done
            }
            record("show", row: "6", verdict: .ask, measured: jump, note: "reply, but slide number unchanged")
            showDidNotMove = true
            say("`show` replied, but the slide number is not \(target). Did the screen change?")
        case .failure(let failure):
            record("show", row: "6", verdict: failure.verdict, measured: jump, note: failure.message)
            say("`show` failed: \(failure.message) (\(failure.code)).")
            // The app may still execute it, so no second way of jumping is tried on top.
            if failure.kind != .other { return ExitCode.failed }
        }
        return try goToBySwitcher(slide: target, showDidNotMove: showDidNotMove)
    }

    private func goToBySwitcher(slide target: Int, showDidNotMove: Bool) throws -> Int32 {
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
            record("slide switcher", row: "6", verdict: failure.verdict, measured: measured, note: failure.message)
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
        // The slide number does follow a jump, so `show` leaving it alone means `show` did nothing.
        if showDidNotMove {
            record(
                "show", row: "6", verdict: .no,
                note: "replied, but did not move the slide number; the switcher did")
        }
        record(
            "slide switcher", row: "6", verdict: .caveat, measured: last, effectLag: lag,
            note: "the switcher reached slide \(target); was it visible to the audience?")
        say("Worked: slide switcher, slide \(target) after \(lag.ms). Was the switcher visible?")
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
            record(event.name, row: "8", verdict: failure.verdict, measured: measured, note: failure.message)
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
