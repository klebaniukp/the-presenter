import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation

// next, previous, burst, goto, stop, end-test, notes

extension Session {
    /// One event per press. A press that fails ends the series: sending another could skip a slide.
    func step(_ command: String, _ event: AppleEvent, count: Int, every: Duration) throws(CommandError) {
        try requireShow()
        let first = try showState()
        var last = first
        var sent = 0
        var unchanged = 0
        var failure: AEFailure?
        var focus: [FocusChange] = []
        var lastSentAt: ContinuousClock.Instant?

        for press in 1...count {
            if let lastSentAt {
                let left = lastSentAt + every - ContinuousClock.now
                if left > .zero { Thread.sleep(forTimeInterval: left.seconds) }
            }
            let before = last
            var now = before
            let done = try focused { () throws(CommandError) -> (measured: Measured, lag: Duration?) in
                let measured = try measure(event, row: RowID.stepping)
                let changed = lag(since: measured.sentAt) {
                    now = try showState()
                    return now.changed(from: before)
                }
                return (measured, changed)
            }
            sent = press
            lastSentAt = done.value.measured.sentAt
            focus.append(done.focus)
            last = now
            failure = done.value.measured.sample.failure

            let reply = failure.map(describe) ?? milliseconds(done.value.measured.sample.reply)
            var line = "press \(press): reply \(reply), slide \(text(before.slide)) -> \(text(now.slide)), "
            line += "position \(text(before.position)) -> \(text(now.position)), state \(now.state ?? "?")"
            if let effect = done.value.lag {
                line += ", changed after \(milliseconds(effect))"
                if now.slide != nil, now.slide == before.slide { line += ", same slide" }
                record(lag: effect, row: RowID.position, command: command)
                record(lag: effect, row: RowID.stepping, command: command)
            } else {
                unchanged += 1
                line += ", same slide (no change within \(environment.effectTimeout))"
            }
            print(line)

            if failure != nil {
                print("not repeated; stopping after press \(press)")
                break
            }
            if now.isOver {
                print("the show ended")
                break
            }
        }
        recordFocus(command, focus)

        let summary = "\(sent) of \(count) presses, slide \(text(first.slide)) -> \(text(last.slide)), "
            + "\(unchanged) without any change"
        print(summary)
        guard let failure else {
            verdict(RowID.stepping, command, .ask, "\(summary): check the builds on screen")
            return
        }
        let note = "\(summary); press \(sent): \(describe(failure))"
        verdict(RowID.stepping, command, failure.kind == .timeout ? .caveat : .no, note)
        throw .failed(note)
    }

    func burst(count: Int) throws(CommandError) {
        try requireShow()
        let first = try showState()
        var replied = 0
        var failure: AEFailure?
        let done = try focused { () throws(CommandError) -> ShowState in
            for _ in 1...count {
                if let failed = try measure(PPT.goToNextSlide, row: RowID.stepping).sample.failure {
                    failure = failed
                    break
                }
                replied += 1
            }
            // Give the show time to work through what it was sent before reading where it is.
            Thread.sleep(forTimeInterval: environment.effectTimeout.seconds)
            return try showState()
        }
        recordFocus("burst", [done.focus])

        let after = done.value
        let summary = "\(count) asked, \(replied) replied, slide \(text(first.slide)) -> \(text(after.slide)), "
            + "position \(text(first.position)) -> \(text(after.position))"
        print(summary)
        guard let failure else {
            verdict(RowID.stepping, "burst", .ask, "\(summary): compare with the builds of those slides")
            return
        }
        let note = "\(summary); \(describe(failure))"
        print("not repeated; stopped")
        verdict(RowID.stepping, "burst", failure.kind == .timeout ? .caveat : .no, note)
        throw .failed(note)
    }

    func goto(_ target: Int) throws(CommandError) {
        try requireShow()
        let total = try requiredInt(PPT.countSlides)
        guard target <= total else { throw .failed("slide \(target) is past the last slide, \(total)") }
        guard try requiredInt(PPT.slideIndex) != target else {
            throw .failed("already on slide \(target); move elsewhere first, so that a jump can be seen")
        }

        let candidates = [
            ("go to slide on the slide show view", PPT.goToSlide(target, in: PPT.showView)),
            ("go to slide on the document window view", PPT.goToSlide(target, in: PPT.documentView)),
        ]
        var focus: [FocusChange] = []
        var worked: Int?
        for (index, (label, event)) in candidates.enumerated() {
            let done = try focused { () throws(CommandError) -> (measured: Measured, lag: Duration?) in
                let measured = try measure(event, row: RowID.goto)
                return (measured, lag(since: measured.sentAt) { try int(PPT.slideIndex) == target })
            }
            focus.append(done.focus)
            let reply = done.value.measured.sample.failure.map(describe)
                ?? milliseconds(done.value.measured.sample.reply)
            guard let effect = done.value.lag else {
                print("\(label): reply \(reply), did not reach slide \(target)")
                continue
            }
            print("\(label): reply \(reply), slide \(target) after \(milliseconds(effect)): worked")
            record(lag: effect, row: RowID.goto, command: "goto")
            worked = index
            break
        }
        recordFocus("goto", focus)

        switch worked {
        case 0: verdict(RowID.goto, "goto", .works, "\(candidates[0].0) worked")
        case let index?: verdict(RowID.goto, "goto", .caveat, "only \(candidates[index].0) worked")
        case nil:
            verdict(RowID.goto, "goto", .no, "no candidate reached slide \(target)")
            throw .failed("no way of jumping to slide \(target) worked")
        }
    }

    func stop() throws(CommandError) {
        try requireShow()
        let done = try focused { () throws(CommandError) -> (measured: Measured, lag: Duration?) in
            let measured = try measure(PPT.exitSlideShow, row: RowID.stop)
            return (measured, lag(since: measured.sentAt) { try int(PPT.countShowWindows) == 0 })
        }
        recordFocus("stop", [done.focus])
        let failure = done.value.measured.sample.failure
        print("reply: \(failure.map(describe) ?? milliseconds(done.value.measured.sample.reply))")
        guard let effect = done.value.lag else {
            print("the slide show window is still there")
            verdict(RowID.stop, "stop", .no, failure.map(describe) ?? "the show window stayed")
            throw .failed("the show did not stop")
        }
        print("show window gone after \(milliseconds(effect))")
        verdict(
            RowID.stop, "stop", failure == nil ? .works : .caveat,
            failure.map { "window gone, but \(describe($0))" } ?? "show window gone", effectLag: effect)
    }

    static var endTestPresses: Int { 30 }

    /// Goes to the last slide and presses Next until the show ends by state or by losing its window.
    func endTest() throws(CommandError) {
        try requireShow()
        let total = try requiredInt(PPT.countSlides)
        let windowsAtStart = Set(windows().map(\.id))

        let jump = try measure(PPT.goToLastSlide, row: RowID.endOfShow)
        let atLast = lag(since: jump.sentAt) { try int(PPT.slideIndex) == total }
        print("go to last slide (\(total)): \(atLast.map(milliseconds) ?? "not confirmed")")
        if let failure = jump.sample.failure, atLast == nil, failure.kind == .timeout {
            verdict(RowID.endOfShow, "end-test", .caveat, "go to last slide: \(describe(failure))")
            throw .failed("go to last slide: \(describe(failure)); not repeated")
        }

        var focus: [FocusChange] = []
        var seen = try showState()
        for press in 1...Self.endTestPresses {
            var stateDone: Duration?
            var windowClosed: Duration?
            var onScreenGone: Duration?
            var gone: [Int] = []
            var now = seen
            let done = try focused { () throws(CommandError) -> Measured in
                let measured = try measure(PPT.goToNextSlide, row: RowID.endOfShow)
                _ = lag(since: measured.sentAt) {
                    let elapsed = ContinuousClock.now - measured.sentAt
                    let state = try showState()
                    let missing = windowsAtStart.subtracting(windows().map(\.id)).sorted()
                    if state != now || missing != gone {
                        (now, gone) = (state, missing)
                        sample(press: press, elapsed: elapsed, state: state, gone: missing)
                    }
                    if state.state == "done", stateDone == nil { stateDone = elapsed }
                    if state.windows == 0, windowClosed == nil { windowClosed = elapsed }
                    if !missing.isEmpty, onScreenGone == nil { onScreenGone = elapsed }
                    // After the first signal, keep looking for the other until the timeout.
                    return stateDone != nil && windowClosed != nil
                }
                return measured
            }
            focus.append(done.focus)
            seen = now
            let failure = done.value.sample.failure
            print(
                "press \(press): reply \(failure.map(describe) ?? milliseconds(done.value.sample.reply)), "
                    + "slide \(text(now.slide)), state \(now.state ?? "?"), show windows \(text(now.windows))")

            if environment.appPID() == nil || failure?.kind == .notRunning {
                try endFailed(.no, "PowerPoint quit at press \(press)", focus: focus)
            }
            // The app's own count, or a window gone from the screen while the app no longer says.
            let windowLost = windowClosed ?? (now.windows == nil ? onScreenGone : nil)
            if let stateDone {
                let window = windowLost.map { "show window closed after \(milliseconds($0))" }
                    ?? "show window still open after \(environment.effectTimeout)"
                ended("by state after press \(press) (\(milliseconds(stateDone))); \(window)", stateDone, focus: focus)
                return
            }
            if let windowLost {
                ended("by window loss after press \(press) (\(milliseconds(windowLost)))", windowLost, focus: focus)
                return
            }
            if let failure {
                try endFailed(
                    failure.kind == .timeout ? .caveat : .no,
                    "press \(press): \(describe(failure)); not repeated", focus: focus)
            }
        }
        try endFailed(.no, "not ended: gave up after \(Self.endTestPresses) presses", focus: focus)
    }

    private func sample(press: Int, elapsed: Duration, state: ShowState, gone: [Int]) {
        environment.log(
            LogRecord(
                command: "end-test sample",
                details: [
                    "press": String(press), "elapsedMilliseconds": String(format: "%.1f", elapsed.milliseconds),
                    "slide": text(state.slide), "position": text(state.position), "state": state.state ?? "?",
                    "showWindows": text(state.windows), "windowsGone": String(gone.count),
                ]))
    }

    private func ended(_ how: String, _ lag: Duration, focus: [FocusChange]) {
        print("ended \(how)")
        recordFocus("end-test", focus)
        verdict(RowID.endOfShow, "end-test", .works, "ended \(how)", effectLag: lag)
    }

    private func endFailed(_ result: Verdict, _ note: String, focus: [FocusChange]) throws(CommandError) {
        recordFocus("end-test", focus)
        verdict(RowID.endOfShow, "end-test", result, note)
        throw .failed(note)
    }

    func notes(_ requested: Int?) throws(CommandError) {
        try requirePresentation()
        let slide: Int
        if let requested {
            slide = requested
        } else {
            try requireShow()
            slide = try requiredInt(PPT.slideIndex)
        }
        let total = try requiredInt(PPT.countSlides)
        guard slide >= 1, slide <= total else { throw .failed("there is no slide \(slide); the deck has \(total)") }

        func failed(_ event: AppleEvent, _ failure: AEFailure) -> CommandError {
            verdict(RowID.notes, "notes", .no, "\(event.name): \(describe(failure))")
            return .failed("\(event.name): \(describe(failure))")
        }

        let countEvent = PPT.countPlaceHolders(slide: slide)
        let counted = try measure(countEvent, row: RowID.notes)
        if let failure = counted.sample.failure { throw failed(countEvent, failure) }
        guard case .success(.int(let places)) = counted.result else {
            throw .failed("\(countEvent.name): unexpected reply")
        }

        var notes: String?
        for index in stride(from: 1, through: places, by: 1) {
            let typeEvent = PPT.placeholderType(index, slide: slide)
            let type = try measure(typeEvent, row: RowID.notes)
            if let failure = type.sample.failure { throw failed(typeEvent, failure) }
            guard case .success(.enumCode(PPT.bodyPlaceholder)) = type.result else { continue }

            let textEvent = PPT.placeholderText(index, slide: slide)
            let content = try measure(textEvent, row: RowID.notes)
            if let failure = content.sample.failure { throw failed(textEvent, failure) }
            if case .success(.text(let value)) = content.result { notes = value } else { notes = "" }
            break
        }

        // The text itself stays on screen: logs and the table only get its length.
        let length = notes?.count ?? 0
        let preview = (notes ?? "").prefix(40).split(whereSeparator: \.isNewline).joined(separator: " ")
        print("slide \(slide) notes: \(length) characters")
        if length > 0 { print(preview) }
        if notes == nil {
            print("no notes body placeholder on this slide (\(places) placeholder(s))")
            verdict(RowID.notes, "notes", .caveat, "slide \(slide): no body placeholder on the notes page")
        } else {
            verdict(RowID.notes, "notes", .works, "slide \(slide): \(length) characters")
        }
    }
}
