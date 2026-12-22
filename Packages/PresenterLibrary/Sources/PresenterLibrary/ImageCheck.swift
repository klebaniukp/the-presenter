import CoreGraphics
import Foundation
import ImageIO

extension PreflightIssue {
    static let fileDamaged = PreflightIssue(
        id: "file.damaged", severity: .red, text: "The file is damaged or is not what its name says.", slides: [])
    static let imageTruncated = PreflightIssue(
        id: "image.truncated", severity: .amber, text: "An image is incomplete and may be partly grey.", slides: [])
    static let imageHuge = PreflightIssue(
        id: "image.huge", severity: .amber, text: "An image is very large and may appear late.", slides: [])
    static let imageAnimated = PreflightIssue(
        id: "image.animated", severity: .amber, text: "Only the first picture of an animated image is shown.", slides: [])
}

/// The checks of one image file. It blocks: call it off the main thread.
///
/// The issues carry no slide numbers. For an image of a folder the caller adds them, and decides what one damaged
/// image means for the whole deck.
func checkImage(_ url: URL, limits: LibraryLimits = LibraryLimits()) -> [PreflightIssue] {
    let uncached = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let file = FileBytes(url),
          let source = CGImageSourceCreateWithURL(url as CFURL, uncached),
          case let pictures = CGImageSourceGetCount(source), pictures > 0,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, uncached) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0
    else { return [.fileDamaged] }

    let isHuge = width > limits.imageHugePixels / height
    // A cut TIFF or GIF is only found out by drawing it. A huge one is left to the player: it costs too much twice.
    if !isHuge {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCache: false,
        ] as CFDictionary
        guard CGImageSourceCreateThumbnailAtIndex(source, 0, options) != nil else { return [.fileDamaged] }
    }

    var issues: [PreflightIssue] = []
    switch imageStructure(of: file, maxParts: limits.structureParts) {
    case .cut: issues.append(.imageTruncated)
    case .broken: return [.fileDamaged]
    case .whole, .unknown: break
    }
    if isHuge { issues.append(.imageHuge) }
    if pictures > 1 { issues.append(.imageAnimated) }
    return issues
}

/// Whether the file holds all that its layout announces. ImageIO calls a cut file complete, so this is asked of the
/// bytes, for the formats of which ImageIO still draws a picture when they are cut.
private func imageStructure(of file: FileBytes, maxParts: Int) -> FileStructure {
    let start = file.read(at: 0, count: Int(min(file.size, 12))) ?? []
    if start.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return pngStructure(of: file, maxParts: maxParts) }
    if start.starts(with: [0xFF, 0xD8]) { return jpegStructure(of: file) }
    if start.starts(with: Array("BM".utf8)) { return announcedLength(of: file, at: 2, adding: 0) }
    if start.starts(with: Array("RIFF".utf8)), start.dropFirst(8).elementsEqual("WEBP".utf8) {
        return announcedLength(of: file, at: 4, adding: 8)
    }
    if start.dropFirst(4).starts(with: Array("ftyp".utf8)) { return boxStructure(of: file, maxBoxes: maxParts) }
    return .unknown
}

/// BMP and WebP say near their start how long they are: 4 bytes, the first one the lowest.
private func announcedLength(of file: FileBytes, at offset: UInt64, adding: UInt64) -> FileStructure {
    guard let bytes = file.read(at: offset, count: 4) else { return .cut }
    return file.size < bigEndian(bytes.reversed()) + adding ? .cut : .whole
}

/// Chunk by chunk to `IEND`. What comes after it does not count.
private func pngStructure(of file: FileBytes, maxParts: Int) -> FileStructure {
    var offset: UInt64 = 8
    for _ in 0..<maxParts {
        guard let header = file.read(at: offset, count: 8) else { return .cut }
        // Length, type, data, checksum. `offset` is inside the file and the length has 32 bits: no overflow.
        let end = offset + 12 + bigEndian(header[0..<4])
        guard end <= file.size else { return .cut }
        if header[4..<8].elementsEqual("IEND".utf8) { return .whole }
        offset = end
    }
    return .broken
}

/// Marker by marker to the end-of-image marker that follows picture data. Segments are stepped over, so that the end
/// of a preview inside them does not count, and nor does anything after the end.
private func jpegStructure(of file: FileBytes) -> FileStructure {
    var offset: UInt64 = 2
    var hasScan = false
    while let found = file.index(of: 0xFF, from: offset) {
        var position = found + 1
        while file.byte(at: position) == 0xFF { position += 1 } // fill bytes
        guard let marker = file.byte(at: position) else { break }
        offset = position + 1
        switch marker {
        case 0xD9 where hasScan: return .whole
        case 0x00, 0x01, 0xD0...0xD9: continue // no length follows: a data byte FF, a restart, a start or an early end
        default:
            guard let high = file.byte(at: offset), let low = file.byte(at: offset + 1) else { return .cut }
            offset += max(2, bigEndian([high, low]))
            if marker == 0xDA { hasScan = true }
        }
    }
    return .cut
}
