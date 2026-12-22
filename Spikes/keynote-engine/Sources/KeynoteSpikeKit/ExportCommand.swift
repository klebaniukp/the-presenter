import CoreGraphics
import EngineKit
import struct EngineKit.AppleEvent  // CoreServices has a type of the same name
import Foundation
import ImageIO

/// What an export left on disk.
struct ExportSummary: Equatable {
    var files = 0
    /// Images for PNG, pages for PDF: compared with the slide count.
    var items = 0
    /// Of the first image in pixels, or of the first PDF page in points.
    var size: String?

    var text: String {
        "\(files) file(s), \(items) image(s) or page(s), first \(size ?? "of unknown size")"
    }

    init(at url: URL, format: ExportFormat) {
        let files = Self.files(at: url)
        self.files = files.count
        switch format {
        case .png:
            let images = files.filter { ["png", "jpg", "jpeg", "tif", "tiff"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.path < $1.path }
            items = images.count
            if let first = images.first,
               let source = CGImageSourceCreateWithURL(first as CFURL, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? Int,
               let height = properties[kCGImagePropertyPixelHeight] as? Int {
                size = "\(width)x\(height) px"
            }
        case .pdf:
            guard let document = CGPDFDocument(url as CFURL) else { return }
            items = document.numberOfPages
            if let box = document.page(at: 1)?.getBoxRect(.mediaBox) {
                size = "\(Int(box.width))x\(Int(box.height)) pt"
            }
        }
    }

    private static func files(at url: URL) -> [URL] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
        else { return [] }
        guard isDirectory.boolValue else { return [url] }
        let found = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        return (found?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }
}

extension Session {
    /// Writes `<out>/png/` or `<out>/deck.pdf`, and never over something that is already there.
    func export(format: ExportFormat, out: URL, allStages: Bool) throws -> Int32 {
        let slides = try requireDocument()
        let destination = out.appending(path: format == .png ? "png" : "deck.pdf")
        guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else {
            throw Halt(message: "\(destination.lastPathComponent) already exists there. Choose another --out.")
        }
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } catch {
            throw Halt(message: "Cannot create the --out folder: \(error.localizedDescription)")
        }

        let event = Keynote.export(to: destination, format: format, allStages: allStages)
        let command = allStages ? "\(event.name) all stages" : event.name
        let measured = try send(event, DefaultTimeout.export)
        if case .failure(let failure) = measured.result {
            let found = ExportSummary(at: destination, format: format)
            record(
                command, row: "10", verdict: failure.verdict, measured: measured, file: destination,
                note: "\(failure.tableNote); \(found.text)")
            say("Export failed: \(failure.message) (\(failure.code)). On disk: \(found.text). "
                + "Was there a file-access dialog?")
            return ExitCode.failed
        }
        _ = waitUntil(since: measured.sentAt, poll: timings.poll, timeout: timings.effect) {
            FileManager.default.fileExists(atPath: destination.path(percentEncoded: false))
        }
        let summary = ExportSummary(at: destination, format: format)
        // With all stages the count is the question, not an error.
        let verdict: Verdict = summary.items == 0 ? .ask : !allStages && summary.items != slides ? .caveat : .works
        let note = "\(summary.text); \(slides) slides"
        record(command, row: "10", verdict: verdict, measured: measured, file: destination, note: note)
        say("Reply \(measured.sample.reply.ms): \(note). Was there a file-access dialog?")
        return ExitCode.done
    }
}
