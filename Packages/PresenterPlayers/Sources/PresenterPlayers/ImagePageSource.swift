import CoreGraphics
import Foundation
import ImageIO
import PresenterCore
import UniformTypeIdentifiers

/// One image file, or the images at the top level of a folder, one per slide.
actor ImagePageSource: PageSource {
    /// Decoding blocks, so it has a queue of its own rather than a thread of the shared pool.
    private let queue = DispatchSerialQueue(label: "app.presenter.players.images", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let url: URL
    /// A bigger image is treated as unreadable.
    private let maxSourcePixels: Int
    private var files: [URL] = []

    init(url: URL, maxSourcePixels: Int = 200_000_000) {
        self.url = url
        self.maxSourcePixels = maxSourcePixels
    }

    func open() async throws(PlayerError) -> Int {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw .fileMissing }
        files = isFolder.boolValue ? try PagedPlayer.imageFiles(in: url) : [url]
        guard !files.isEmpty else { throw .empty }
        return files.count
    }

    func render(_ page: Int, fitting: PixelSize) async throws(PlayerError) -> CGImage {
        guard files.indices.contains(page - 1) else { throw .unreadable }
        let file = files[page - 1]
        let uncached = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, uncached),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, uncached) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxSourcePixels / height
        else { throw FileManager.default.fileExists(atPath: file.path) ? .unreadable : .fileMissing }

        // Orientations 5 to 8 turn the picture on its side.
        let turned = (properties[kCGImagePropertyOrientation] as? Int).map { (5...8).contains($0) } ?? false
        let shown = turned ? (width: height, height: width) : (width: width, height: height)
        let scale = min(1, Double(fitting.width) / Double(shown.width), Double(fitting.height) / Double(shown.height))
        let options = [
            // Without "always", a small thumbnail embedded in a photo would be used.
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int((Double(max(width, height)) * scale).rounded())),
            kCGImageSourceShouldCache: false,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options), let decoded = Self.decoded(image)
        else { throw .unreadable }
        return decoded
    }

    func notes(for page: Int) async -> String? { nil }

    /// Drawn into a bitmap of our own, so that nothing is left to decode when it is displayed.
    private static func decoded(_ image: CGImage) -> CGImage? {
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        }
        // Keep a wide-gamut RGB space; grey, CMYK, indexed and extended ranges become sRGB.
        let own = image.colorSpace.flatMap { $0.model == .rgb ? context($0) : nil }
        guard let target = own ?? CGColorSpace(name: CGColorSpace.sRGB).flatMap(context) else { return nil }
        target.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return target.makeImage()
    }
}

extension PagedPlayer {
    /// An image file, or a folder of images as a deck. Touches no file until preload or start.
    public static func images(url: URL, outputSize: CGSize, options: PagedOptions = .init()) -> PagedPlayer {
        PagedPlayer(source: ImagePageSource(url: url), outputSize: outputSize, options: options)
    }

    /// The files that `images(url:)` shows for a folder, in slide order: regular, visible files with an image type
    /// ImageIO reads, numbers in number order. It reads the disk.
    public nonisolated static func imageFiles(in folder: URL) throws(PlayerError) -> [URL] {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        } catch { throw .unreadable }
        let readable = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
        return entries.filter { entry in
            // A symbolic link is not a regular file, so none can lead out of the folder.
            guard (try? entry.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let type = UTType(filenameExtension: entry.pathExtension) else { return false }
            return type.conforms(to: .image) && readable.contains(type.identifier)
        }.sorted {
            let (a, b) = ($0.lastPathComponent, $1.lastPathComponent)
            let order = a.localizedStandardCompare(b)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
    }
}
