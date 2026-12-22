import Foundation
import PresenterCore

/// The checks of the library: which kind goes where. Every call made from here has a deadline or a watchdog and ends
/// soon after a cancel, since the library's queue puts no time limit of its own on a check.
struct EntryProcessor: EntryProcessing {
    /// What a Keynote file, which is a ZIP archive, begins with.
    private static let zipHeader: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let keynoteUnchecked = PreflightIssue(
        id: "keynote.unchecked", severity: .note, text: "Keynote decks can only be checked by Keynote.", slides: [])

    var limits = LibraryLimits()
    var abandoned = AbandonedWork.shared

    func process(_ job: ProcessingJob) async throws(CancellationError) -> ProcessingOutcome {
        switch job.kind {
        case .pdf, .images, .video:
            return try await AssetWriter(limits: limits, abandoned: abandoned).process(job)
        case .powerpoint:
            // No `assets.missing`: the safe-mode copy of a deck comes with M6, so none has failed.
            let checked = try await PPTXCheck(limits: limits, abandoned: abandoned).check(job)
            return Self.withoutAssets(checked.report, slideCount: checked.slideCount)
        case .keynote:
            return Self.withoutAssets(try await keynote(job.content))
        case .html: // refused at import
            return Self.withoutAssets(PreflightReport(issues: [], isComplete: false))
        }
    }

    /// Only Keynote can read a deck (M5): all that is looked at here is that there is one.
    private func keynote(_ content: URL) async throws(CancellationError) -> PreflightReport {
        var issues = [Self.keynoteUnchecked]
        do {
            let isDeck = try await runBlocking(stall: limits.copyStallSeconds, abandoned: abandoned) { _ in
                Self.looksLikeKeynote(content)
            }
            if !isDeck { issues.insert(.fileDamaged, at: 0) }
        } catch BlockingError.stalled {
            issues.insert(.checkTimeout, at: 0)
        } catch {
            throw CancellationError() // the work throws nothing
        }
        return PreflightReport(issues: issues, isComplete: false)
    }

    /// A package, which is a folder, with something in it, or a file that begins as a ZIP archive. Blocks.
    private static func looksLikeKeynote(_ content: URL) -> Bool {
        let path = content.path(percentEncoded: false)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return false }
        guard isFolder.boolValue else { return FileBytes(content)?.read(at: 0, count: zipHeader.count) == zipHeader }
        return (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == false
    }

    private static func withoutAssets(_ report: PreflightReport, slideCount: Int? = nil) -> ProcessingOutcome {
        ProcessingOutcome(report: report, slideCount: slideCount, safe: .none, safeSlideCount: 0, thumbnailCount: 0)
    }
}
