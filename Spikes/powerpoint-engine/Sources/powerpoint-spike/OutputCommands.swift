import CoreGraphics
import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation
import ImageIO

// export, watch, clicks

extension Session {
    func export(_ format: ExportFormat, to directory: URL) throws(CommandError) {
        try requirePresentation()
        let slides = try requiredInt(PPT.countSlides)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw .failed("cannot create the output folder: \(error.localizedDescription)")
        }
        // A new name each time, so that PowerPoint never has a reason to ask about replacing.
        let stamp = "export-\(Int(Date().timeIntervalSince1970 * 1000))"
        let target = directory.appending(path: format == .pdf ? stamp + ".pdf" : stamp)
        let before = files(in: directory)
        /// What the export itself should produce: files of its type under its own new name.
        func produced(_ all: [URL: Int]) -> [URL: Int] {
            all.filter { file, _ in
                file.pathExtension.lowercased() == format.rawValue
                    && file.pathComponents.contains { $0.hasPrefix(stamp) }
            }
        }

        var new: [URL: Int] = [:]
        let done = try focused { () throws(CommandError) -> (measured: Measured, lag: Duration?) in
            let measured = try measure(
                PPT.save(to: target, as: format), timeout: DefaultTimeout.export, row: RowID.export, file: target)
            // Files may still be written after the reply: wait until two looks agree, and for a picture
            // of every slide as long as the timeout allows.
            var appeared: Duration?
            _ = waitUntil(since: measured.sentAt, poll: environment.watchInterval, timeout: environment.effectTimeout) {
                let now = produced(files(in: directory))
                defer { new = now }
                if now.isEmpty { return false }
                if appeared == nil { appeared = ContinuousClock.now - measured.sentAt }
                return now == new && (format == .pdf || now.count >= slides)
            }
            return (measured, appeared)
        }

        let written = new.keys.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let readable = written.compactMap { contents(of: $0, format) }
        let found = readable.reduce(0) { $0 + $1.count }
        recordFocus("export", [(done.focus, found > 0)])

        let name = "export \(format.rawValue)"
        let failure = done.value.measured.sample.failure
        print("reply: \(failure.map(describe) ?? milliseconds(done.value.measured.sample.reply))")
        guard found > 0, let appeared = done.value.lag, let size = readable.first?.size else {
            var note = "no readable \(format == .png ? "image" : "PDF page") of its own written"
            let others = files(in: directory).filter { before[$0.key] != $0.value && new[$0.key] == nil }.count
            if others > 0 { note += " (\(others) other new or changed file(s) in the folder)" }
            if let failure { note += ": \(brief(failure))" }
            print(note)
            verdict(RowID.export, name, .no, note)
            throw .failed("\(name): \(note)")
        }
        var note = "\(found) \(format == .png ? "image(s)" : "page(s)") for \(slides) slide(s), \(size), "
            + "after \(milliseconds(appeared))"
        if readable.count < written.count { note += "; \(written.count - readable.count) unreadable file(s)" }
        print(note)
        if let failure { note += "; but \(brief(failure))" }
        verdict(
            RowID.export, name, found == slides && failure == nil ? .works : .caveat, note, effectLag: appeared,
            file: target)
    }

    /// Every file under the folder with its size, without hidden ones such as `.DS_Store`.
    private func files(in directory: URL) -> [URL: Int] {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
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

    /// One image with its pixels, or the pages of a PDF with their size; nil if the file cannot be read.
    private func contents(of file: URL, _ format: ExportFormat) -> (count: Int, size: String)? {
        if format == .pdf {
            guard let document = CGPDFDocument(file as CFURL), let page = document.page(at: 1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            return (document.numberOfPages, "\(Int(box.width)) x \(Int(box.height)) pt")
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (1, "\(width) x \(height) px")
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
