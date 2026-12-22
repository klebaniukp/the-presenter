import Foundation

/// The limits of the library, in one place so that tests can lower them. Sizes are decimal, as macOS shows them.
package struct LibraryLimits: Sendable {
    private static let megabyte: Int64 = 1_000_000
    private static let gigabyte: Int64 = 1_000_000_000

    // The source.
    var videoBytes = 50 * gigabyte
    var presentationBytes = 4 * gigabyte // PowerPoint and Keynote
    var pdfBytes = 2 * gigabyte
    var imageBytes = gigabyte // one image
    var imageFolderBytes = 10 * gigabyte
    var folderFiles = 5_000 // in a folder of images or a package
    var packageDepth = 8

    // Copying and processing.
    var freeBytes = 2 * gigabyte // kept free, checked again before each asset file
    var copyPieceBytes = 1_000_000
    var copyStallSeconds: TimeInterval = 30
    var slides = 2_000 // slides or pages
    var assetBytes = 4 * gigabyte // per entry
    var pageSeconds: TimeInterval = 20 // drawing one page
    var openSeconds: TimeInterval = 30 // opening a file
    var abandonedThreads = 3 // after this many in one run, a new check does not start
    var attempts = 2 // at this many, a check that never ended is not tried again
    var progressInterval: TimeInterval = 0.25 // between two progress changes of an entry
    var closeSeconds: TimeInterval = 2

    // The video, sound and scripts inside a PDF.
    var pdfAnnotations = 100_000 // looked at in one file, counting repeats: about 0.1 s
    var pdfScanSeconds: TimeInterval = 10

    // PPTX.
    package var pptxSeconds: TimeInterval = 60 // all checks without the embedded videos
    package var zipEntries = 20_000
    var zipDirectoryBytes = 16 * megabyte
    var xmlPartBytes = 32 * megabyte
    var xmlTotalBytes = 128 * megabyte
    var xmlElements = 5_000_000 // per part
    var xmlDepth = 256
    var xmlAttributes = 1_000 // in one tag: the parser's time grows with their square
    var xmlNamespaces = 1_000 // declarations in scope: the parser searches them one by one
    var xmlAttributeBytes = 1_000_000 // one value
    var relationships = 100_000 // in one deck
    var videosPerSlide = 100 // more are not listed
    var fonts = 1_000 // different names, of the runs and of the embedded fonts each
    var fontNameBytes = 200 // a longer name is left out
    var embeddedVideoBytes = 4 * gigabyte // each
    var pptxVideos = 50 // embedded videos of one deck that are checked
    var pptxVideoSeconds: TimeInterval = 300 // for all of them together
    package var unpackedBytes = 20 * gigabyte // declared by the archive: refused above this
    var unpackedRatioBytes = gigabyte // or above this and `unpackedRatio` times the file
    var unpackedRatio: Int64 = 200

    package var titleCharacters = 200

    // Images and videos.
    var structureParts = 1_000_000 // boxes of a movie or HEIC picture, chunks of a PNG
    var imageHugePixels = 100_000_000 // above this it is slow; the player refuses twice as much
    var videoSize = CGSize(width: 4096, height: 2304) // above this a video is heavy
    var softwareVideoSize = CGSize(width: 1920, height: 1080) // the same without a hardware decoder
    var videoFrameRate: Float = 60.5 // over 60 a second, with room for rounding
    var soundLeadSeconds = 0.1 // sound before the first picture, which the player leaves out

    // Slides, their safe-mode copies and thumbnails.
    var safeSide = 3840 // longest side of a safe-mode picture
    var safeQuality = 0.9 // JPEG
    var thumbnailSide = 480
    var thumbnailQuality = 0.8
    var slowPageSeconds: TimeInterval = 2 // over this a slide is slow to draw
    var widePageRatio = 2.3 // width to height, from which a page may hold speaker notes beside the slide
    var whiteLevel: UInt8 = 250 // red, green and blue from here up count as white
    // Speaker notes are kept in memory until the deck's manifest is written, and safe mode reads all of it. Long real
    // notes are a few thousand characters a slide.
    var slideNoteBytes = 20_000 // of UTF-8, of one slide
    var deckNoteBytes = 4_000_000 // of all slides together: 2,000 bytes on each of 2,000 slides
    // One deck must not hold up the checks after it. A page takes 26 to 77 ms at the show's priority and has taken up
    // to 115 ms at the library's, which is lower (measured): at that, 500 pages take a minute and 2,000 take four, so
    // this is ten and two and a half times as much.
    var deckSeconds: TimeInterval = 600 // drawing and writing the slides of a PDF or image deck

    package init() {}
}
