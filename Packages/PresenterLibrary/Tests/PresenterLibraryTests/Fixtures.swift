import Foundation
import PresenterCore
@testable import PresenterLibrary

let fixtureID = LibraryID(UUID(uuid: (0x1A, 0x2B, 0x3C, 0x4D, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, 1)))

func issue(_ severity: IssueSeverity, _ text: String, slides: [Int] = []) -> PreflightIssue {
    PreflightIssue(id: "test.\(severity.rawValue)", severity: severity, text: text, slides: slides)
}

/// A record of a checked PDF with a safe-mode folder.
func record(id: LibraryID = fixtureID, kind: ItemKind = .pdf, content: String = "deck-1A2B3C4D.pdf",
            safe: SafePlacement = .folder) -> LibraryRecord {
    LibraryRecord(
        id: id, title: "Talk", kind: kind,
        source: SourceFile(originalPath: "/Volumes/STICK/Talk.pdf", checksum: "sha256:abc"), content: content,
        byteCount: 1234, importedAt: Date(timeIntervalSinceReferenceDate: 800_000_000), pdfNotes: .right, slideCount: 2,
        assets: .init(generation: 1, safe: safe, safeSlideCount: 2, thumbnailCount: 2),
        report: PreflightReport(issues: [PreflightIssue(id: "page.slow", severity: .amber,
                                                        text: "Some slides take over 2 seconds to draw.", slides: [2])],
                                isComplete: true),
        processing: .done, attempts: 0)
}

/// A new folder, removed by the caller.
func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("presenter-library-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
