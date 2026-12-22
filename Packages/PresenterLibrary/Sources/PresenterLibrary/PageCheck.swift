import CoreGraphics
import Foundation
import PresenterCore

/// What was seen of the slides of a PDF or of images, and the issues of the catalogue that follow from it.
struct PageCheck: Sendable {
    struct Slide: Sendable {
        var pixels: CGSize? // of the drawn picture; nil: it cannot be drawn
        var seconds: TimeInterval = 0 // that the drawing took
        var isWhite = false
        var hasComment = false // a PDF comment, shown only as a speaker note
        var hasCutNotes = false // over the limit for notes
        var fileIssues: [PreflightIssue] = [] // what `checkImage` found in the file of this slide
    }

    private(set) var slides: [Slide] = []

    mutating func add(_ slide: Slide) { slides.append(slide) }

    /// Whether any slide would show something.
    var hasReadableSlide: Bool { slides.contains { isReadable($0) } }

    /// `total` is the number of slides of the deck, of which perhaps not all were looked at.
    func issues(kind: ItemKind, pdfNotes: PDFNotesPlacement?, total: Int, limits: LibraryLimits) -> [PreflightIssue] {
        var issues: [PreflightIssue] = []

        let unreadable = numbers { !isReadable($0) }
        if !unreadable.isEmpty {
            var issue = Self.pageUnreadable
            issue.severity = unreadable.count == total ? .red : .amber
            issue.slides = unreadable
            issues.append(issue)
        }
        func add(_ found: PreflightIssue, on slides: [Int]) {
            guard !slides.isEmpty else { return }
            var issue = found
            issue.slides = slides
            issues.append(issue)
        }
        add(Self.pageSlow, on: numbers { $0.seconds > limits.slowPageSeconds })
        for found in [PreflightIssue.imageTruncated, .imageHuge, .imageAnimated] {
            add(found, on: numbers { slide in slide.fileIssues.contains { $0.id == found.id } })
        }

        guard kind == .pdf, !slides.isEmpty else { return issues }
        if pdfNotes == nil, numbers({ isWide($0, limits: limits) }).count * 2 > slides.count {
            issues.append(Self.pdfWide) // about the whole file
        }
        if slides.count == total, slides.allSatisfy(\.isWhite) { issues.append(Self.pdfBlank) }
        add(Self.notesShortened, on: numbers(\.hasCutNotes))
        if pdfNotes == nil { add(Self.pdfComments, on: numbers(\.hasComment)) }
        return issues
    }

    /// `text`, or its beginning up to the last whole character that fits into `bytes` bytes of UTF-8.
    static func shortened(_ text: String, to bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var end = text.startIndex
        var used = 0
        while end < text.endIndex {
            let next = text.index(after: end)
            used += text.utf8.distance(from: end, to: next)
            guard used <= bytes else { break }
            end = next
        }
        return String(text[..<end]) // a copy of its own, so the long text is let go
    }

    private func isReadable(_ slide: Slide) -> Bool {
        slide.pixels != nil && !slide.fileIssues.contains { $0.id == PreflightIssue.fileDamaged.id }
    }

    /// The drawn sides are whole pixels, so half a pixel of rounding is allowed for.
    private func isWide(_ slide: Slide, limits: LibraryLimits) -> Bool {
        guard let pixels = slide.pixels else { return false }
        return pixels.width >= limits.widePageRatio * (pixels.height - 0.5)
    }

    /// The 1-based numbers of the slides that match.
    private func numbers(_ matches: (Slide) -> Bool) -> [Int] {
        slides.indices.filter { matches(slides[$0]) }.map { $0 + 1 }
    }
}

extension PageCheck {
    static let filePassword = PreflightIssue(
        id: "file.password", severity: .red, text: "The file needs a password. Ask the speaker for an unlocked copy.",
        slides: [])
    static let assetsMissing = PreflightIssue(
        id: "assets.missing", severity: .amber,
        text: "There is no safe-mode copy, so nothing takes over if this item fails.", slides: [])
    static let pageSlow = PreflightIssue(
        id: "page.slow", severity: .amber, text: "Some slides take over 2 seconds to draw.", slides: [])
    static let pageUnreadable = PreflightIssue(
        id: "page.unreadable", severity: .amber, text: "Some slides cannot be read and will be black.", slides: [])
    static let pdfWide = PreflightIssue(
        id: "pdf.wide", severity: .amber,
        text: "The pages are very wide and may show speaker notes. Choose where the notes are.", slides: [])
    static let pdfBlank = PreflightIssue(
        id: "pdf.blank", severity: .amber, text: "Every page is white. The file may be damaged.", slides: [])
    static let pdfComments = PreflightIssue(
        id: "pdf.comments", severity: .note, text: "Comments in the PDF are shown only as speaker notes.", slides: [])
    static let pdfMedia = PreflightIssue(
        id: "pdf.media", severity: .amber,
        text: "Video, sound or other media on these pages will not play. Show it as a separate item.", slides: [])
    static let pdfScripts = PreflightIssue(
        id: "pdf.scripts", severity: .note,
        text: "Buttons or animations that need a script or another program will not work.", slides: [])
    static let pdfPartlyChecked = PreflightIssue(
        id: "pdf.partly-checked", severity: .amber,
        text: "This PDF is too complex to be checked fully for video and sound. Test it before the show.", slides: [])
    static let notesShortened = PreflightIssue(
        id: "pdf.notes-shortened", severity: .amber,
        text: "Some speaker notes are too long and are cut short in the safe-mode copy.", slides: [])
    static let partlyPrepared = PreflightIssue(
        id: "deck.partly-checked", severity: .amber,
        text: "Preparing the deck took too long, so it was only partly prepared. Test it before the show.", slides: [])
}
