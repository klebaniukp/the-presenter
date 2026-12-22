import CoreGraphics
import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation
import ImageIO

// export, watch, clicks

extension Session {
    func export(_ format: ExportFormat, to directory: URL) throws(CommandError) {
        try requirePresentation()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw .failed("cannot create the output folder: \(error.localizedDescription)")
        }
        // A new name each time, so that PowerPoint never has a reason to ask about replacing.
        let stamp = "export-\(Int(Date().timeIntervalSince1970 * 1000))"
        let target = directory.appending(path: format == .pdf ? stamp + ".pdf" : stamp)
        let before = files(in: directory)

        var new: [URL: Int] = [:]
        let done = try focused { () throws(CommandError) -> (measured: Measured, lag: Duration?) in
            let measured = try measure(
                PPT.save(to: target, as: format), timeout: DefaultTimeout.export, row: RowID.export, file: target)
            // Files may still be written after the reply: wait until two looks agree.
            var appeared: Duration?
            _ = waitUntil(since: measured.sentAt, poll: environment.watchInterval, timeout: environment.effectTimeout) {
                let now = files(in: directory).filter { before[$0.key] != $0.value }
                defer { new = now }
                if now.isEmpty { return false }
                if appeared == nil { appeared = ContinuousClock.now - measured.sentAt }
                return now == new
            }
            return (measured, appeared)
        }
        recordFocus("export", [done.focus])

        let name = "export \(format.rawValue)"
        let failure = done.value.measured.sample.failure
        print("reply: \(failure.map(describe) ?? milliseconds(done.value.measured.sample.reply))")
        guard let appeared = done.value.lag, !new.isEmpty else {
            let note = "no file written\(failure.map { ": \(describe($0))" } ?? "")"
            print(note)
            verdict(RowID.export, name, .no, note)
            throw .failed("\(name): \(note)")
        }
        let written = new.keys.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let size = written.first.flatMap(dimensions) ?? "size unknown"
        print("files appeared after \(milliseconds(appeared))")
        print("files: \(written.count), \(size)")
        var note = "\(written.count) file(s), \(size), after \(milliseconds(appeared))"
        if let failure { note += "; but \(describe(failure))" }
        verdict(RowID.export, name, failure == nil ? .works : .caveat, note, effectLag: appeared, file: target)
    }

    /// Every file under the folder with its size.
    private func files(in directory: URL) -> [URL: Int] {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys)
        else { return [:] }
        var found: [URL: Int] = [:]
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                continue
            }
            found[file] = values.fileSize ?? 0
        }
        return found
    }

    /// Pixels of an image, or pages and page size of a PDF.
    private func dimensions(of file: URL) -> String? {
        if file.pathExtension.lowercased() == "pdf" {
            guard let document = CGPDFDocument(file as CFURL), let page = document.page(at: 1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            return "\(document.numberOfPages) page(s) of \(Int(box.width)) x \(Int(box.height)) pt"
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return "\(width) x \(height) px"
    }

    /// Prints what changes in PowerPoint's windows and show, for dialogs and crashes.
    /// Windows are read from the system, so they are seen even while PowerPoint answers nothing.
    func watch(seconds: Int) throws(CommandError) {
        let start = ContinuousClock.now
        let end = start + .seconds(seconds)
        var known: [Int: WindowInfo]?
        var status = ""
        var appeared = 0
        var disappeared = 0
        var timeouts = 0
        var showSeen = false
        var showEnd: String?

        func report(_ line: String) {
            print("\(milliseconds(ContinuousClock.now - start))  \(line)")
            environment.log(LogRecord(command: "watch change", details: ["change": line]))
        }

        while ContinuousClock.now < end {
            let pid = environment.appPID()
            let current = Dictionary(
                (pid.map(environment.windows) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if let known {
                for (id, window) in current.sorted(by: { $0.key < $1.key }) where known[id] == nil {
                    appeared += 1
                    report("appeared: \(windowLine(window))")
                }
                for (id, window) in known.sorted(by: { $0.key < $1.key }) where current[id] == nil {
                    disappeared += 1
                    report("gone: \(windowLine(window))")
                }
            } else {
                print("\(current.count) window(s) at the start")
                for window in current.values.sorted(by: { $0.id < $1.id }) { print("  " + windowLine(window)) }
            }
            known = current

            var now = "PowerPoint is not running"
            if pid != nil {
                switch try read(PPT.countShowWindows) {
                case .success(.int(0)):
                    now = "no slide show"
                    if showSeen, showEnd == nil { showEnd = "the show window closed" }
                case .success:
                    showSeen = true
                    let state = try showState()
                    now = "show: state \(state.state ?? "?"), slide \(text(state.slide))"
                    if state.state == "done", showEnd == nil { showEnd = "slide show state done" }
                case .failure(let failure):
                    if failure.kind == .timeout { timeouts += 1 }
                    now = describe(failure)
                }
            }
            if now != status {
                status = now
                report(now)
            }
            Thread.sleep(forTimeInterval: environment.watchInterval.seconds)
        }

        let summary = "\(appeared) window(s) appeared, \(disappeared) gone, \(timeouts) read(s) timed out"
        print(summary)
        verdict(RowID.dialogs, "watch", .ask, "\(summary): note any dialog and its text")
        if let showEnd { verdict(RowID.endOfShow, "watch", .ask, "while watching, \(showEnd)") }
    }

    /// Needs no PowerPoint: the counts come from the file.
    func clicks(_ deck: URL) throws(CommandError) {
        let slides: [SlideClicks]
        do {
            slides = try ClickCounter.count(deck: deck)
        } catch {
            throw .failed("cannot count clicks: \(error.localizedDescription)")
        }
        guard !slides.isEmpty else {
            print("0 slides")
            return
        }
        for slide in slides {
            print("slide \(slide.number): \(slide.clicks) click effect(s)\(slide.hidden ? " (hidden)" : "")")
        }
        let visible = slides.filter { !$0.hidden }
        print("visible slides: \(visible.count), click effects on them: \(visible.reduce(0) { $0 + $1.clicks })")
        let counts = slides.map { "\($0.number)\($0.hidden ? " (hidden)" : ""): \($0.clicks)" }
        verdict(
            RowID.clicks, "clicks", .ask,
            "XML clicks by slide \(counts.joined(separator: ", ")); compare with print steps and the screen",
            file: deck)
    }
}
