import CoreGraphics
import Foundation
import PDFKit
import PresenterCore

extension PagedPlayer {
    /// `notes`: the half of every page that holds the speaker notes, as in Beamer's "second screen" decks.
    /// `qos`: of the thread that draws. The default is the show's; work beside the show passes a lower one.
    public static func pdf(url: URL, outputSize: CGSize, options: PagedOptions = .init(),
                           notes: PDFNotesPlacement? = nil, qos: DispatchQoS = .userInitiated) -> PagedPlayer {
        PagedPlayer(source: PDFPageSource(url: url, notes: notes, qos: qos), outputSize: outputSize, options: options)
    }
}

/// The pages of a PDF, as displayed: cut to the crop box, then rotated.
actor PDFPageSource: PageSource {
    /// The comment text, in UTF-16 units, that the pages loaded so far may hold before the document is opened again.
    /// PDFKit keeps the annotations of every page it has loaded, text and all, for as long as the document lives: one
    /// large comment shared by many pages is held once for each (5 MB a page, measured). Real decks stay far below.
    static let heldTextLimit = 10_000_000
    /// The most of one page's comments that is joined into its notes, in Unicode scalars: a page may list one large
    /// comment many times.
    static let notesLength = 1_000_000

    /// PDFKit is slow and blocking, so it gets a thread of its own, away from the main one and the shared pool.
    nonisolated let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let url: URL
    private let notesPlacement: PDFNotesPlacement?
    private(set) var document: PDFDocument? // pages hold it weakly, so it lives here
    private var heldText = 0 // by the pages in `countedPages`
    private var countedPages: Set<Int> = []

    init(url: URL, notes: PDFNotesPlacement? = nil, qos: DispatchQoS = .userInitiated) {
        self.url = url
        notesPlacement = notes
        queue = DispatchSerialQueue(label: "app.presenter.players.pdf", qos: qos, autoreleaseFrequency: .workItem)
    }

    func open() async throws(PlayerError) -> Int {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw .fileMissing }
        guard let document = PDFDocument(url: url) else { throw .unreadable }
        // An owner password alone only restricts editing and printing: such a file is not locked.
        guard !document.isLocked else { throw .passwordProtected }
        guard document.pageCount > 0 else { throw .empty }
        self.document = document
        return document.pageCount
    }

    func render(_ page: Int, fitting: PixelSize) async throws(PlayerError) -> CGImage {
        guard let (pdfPage, size) = displayed(page) else { throw .unreadable }
        let slide = notesPlacement?.halves(of: size).slide ?? CGRect(origin: .zero, size: size)
        let scale = min(CGFloat(fitting.width) / slide.width, CGFloat(fitting.height) / slide.height)
        let width = max(Int((slide.width * scale).rounded()), 1)
        let height = max(Int((slide.height * scale).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw .unreadable }
        context.setFillColor(gray: 1, alpha: 1) // PDFKit paints no paper
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // The slide maps exactly onto the bitmap, so rounding cannot let a sliver of the notes in.
        context.scaleBy(x: CGFloat(width) / slide.width, y: CGFloat(height) / slide.height)
        context.translateBy(x: -slide.minX, y: -slide.minY)
        // Not for the stage: text comments (the speaker's) and popups, which are reader windows and paint a comment's
        // text when saved open. Only the display flag changes, in memory, and `notes` does not read it. Nothing here
        // suspends, so no other call on this actor runs in between.
        for annotation in pdfPage.annotations where annotation.type == "Text" || annotation.type == "Popup" {
            annotation.shouldDisplay = false
        }
        pdfPage.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw .unreadable }
        return image
    }

    func notes(for page: Int) async -> String? {
        guard let (pdfPage, size) = displayed(page) else { return nil }
        let text: String?
        if let notesPlacement {
            let toPage = pdfPage.transform(for: .cropBox).inverted()
            text = pdfPage.selection(for: notesPlacement.halves(of: size).notes.applying(toPage))?.string
        } else {
            text = comments(of: pdfPage)
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    /// The page's text comments, one a line. Text annotations only: each brings a "Popup" annotation with the same
    /// contents.
    private func comments(of page: PDFPage) -> String {
        var joined = String.UnicodeScalarView()
        var room = Self.notesLength
        for annotation in page.annotations where annotation.type == "Text" {
            guard room > 0 else { break }
            guard let contents = annotation.contents, !contents.isEmpty else { continue }
            if !joined.isEmpty {
                joined.append("\n")
                room -= 1
            }
            let taken = contents.unicodeScalars.prefix(room)
            room -= taken.count
            joined.append(contentsOf: taken)
        }
        return String(joined)
    }

    /// The page and its size on screen. Nil if there is no such page or nothing of it can be drawn.
    private func displayed(_ page: Int) -> (PDFPage, CGSize)? {
        releaseHeldText()
        // `page(at:)` raises on an index outside the document.
        guard let document, page >= 1, page <= document.pageCount, let pdfPage = document.page(at: page - 1) else { return nil }
        if countedPages.insert(page).inserted {
            for annotation in pdfPage.annotations where heldText <= Self.heldTextLimit {
                heldText += annotation.contents?.utf16.count ?? 0
            }
        }
        let size = pdfPage.bounds(for: .cropBox).applying(pdfPage.transform(for: .cropBox)).size
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        return (pdfPage, size)
    }

    /// Opens the document again when its pages hold too much text, which lets go of the old one and all it keeps.
    /// Only between pages: a page is of no use without its document. If the file can no longer be read, the old
    /// document stays.
    private func releaseHeldText() {
        guard heldText > Self.heldTextLimit, let fresh = PDFDocument(url: url), !fresh.isLocked,
              fresh.pageCount == document?.pageCount else { return }
        document = fresh
        heldText = 0
        countedPages = []
    }
}

private extension PDFNotesPlacement {
    /// The two halves of a displayed page, origin bottom left.
    func halves(of size: CGSize) -> (slide: CGRect, notes: CGRect) {
        let (edge, length): (CGRectEdge, CGFloat) = switch self {
        case .right: (.maxXEdge, size.width)
        case .left: (.minXEdge, size.width)
        case .top: (.maxYEdge, size.height)
        case .bottom: (.minYEdge, size.height)
        }
        let parts = CGRect(origin: .zero, size: size).divided(atDistance: length / 2, from: edge)
        return (parts.remainder, parts.slice)
    }
}
