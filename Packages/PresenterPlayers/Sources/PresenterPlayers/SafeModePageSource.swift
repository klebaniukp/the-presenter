import CoreGraphics
import Foundation
import PresenterCore

extension PagedPlayer {
    /// A safe-mode folder: one image per slide, with videos over them as its manifest says.
    /// A slide that cannot be read is black, the start slide too: this is what is left when the deck itself failed.
    public static func safeMode(url: URL, outputSize: CGSize, options: PagedOptions = .init()) -> PagedPlayer {
        var options = options
        options.toleratesBadStartSlide = true
        let videos = VideoOverlays()
        let source = SafeModePageSource(folder: url) { [weak videos] in videos?.slides = $0 }
        return PagedPlayer(source: source, outputSize: outputSize, options: options, decoration: videos)
    }
}

/// The slides of a safe-mode folder: as its manifest lists them, or without one the folder's images in folder order.
actor SafeModePageSource: PageSource {
    private enum Deck {
        case folder(ImagePageSource)
        /// Nil: the file is missing or outside the folder.
        case listed([URL?], notes: [String?])
    }

    /// Reading the manifest and looking for files blocks, so it has a queue of its own.
    private let queue = DispatchSerialQueue(label: "app.presenter.players.safemode", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let folder: URL
    private let found: @MainActor @Sendable ([Int: [SafeModeOverlay]]) -> Void
    private var deck = Deck.listed([], notes: [])

    /// `found` gets the videos of each slide before `open` returns.
    init(folder: URL, found: @escaping @MainActor @Sendable ([Int: [SafeModeOverlay]]) -> Void = { _ in }) {
        self.folder = folder
        self.found = found
    }

    func open() async throws(PlayerError) -> Int {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) else { throw .fileMissing }
        guard isFolder.boolValue else { throw .unreadable }
        let count: Int
        if let manifest = SafeModeManifest.read(in: folder) {
            deck = .listed(manifest.slides.map { SafeModeManifest.file($0.image, in: folder) },
                           notes: manifest.slides.map(\.notes))
            count = manifest.slides.count
            await found(overlays(of: manifest))
        } else {
            let images = ImagePageSource(url: folder)
            count = try await images.open()
            deck = .folder(images)
        }
        // One readable image is enough; a tiny rendering tells, and applies the same rules as the real one.
        for page in 1...count where (try? await render(page, fitting: PixelSize(width: 1, height: 1))) != nil {
            return count
        }
        throw .unreadable
    }

    func render(_ page: Int, fitting: PixelSize) async throws(PlayerError) -> CGImage {
        switch deck {
        case .folder(let images):
            return try await images.render(page, fitting: fitting)
        case .listed(let files, _):
            guard files.indices.contains(page - 1), let file = files[page - 1] else { throw .fileMissing }
            let image = ImagePageSource(url: file)
            _ = try await image.open()
            return try await image.render(1, fitting: fitting)
        }
    }

    func notes(for page: Int) async -> String? {
        guard case .listed(_, let notes) = deck, notes.indices.contains(page - 1) else { return nil }
        return notes[page - 1].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// By slide number, without the videos that are not there.
    private func overlays(of manifest: SafeModeManifest) -> [Int: [SafeModeOverlay]] {
        var slides: [Int: [SafeModeOverlay]] = [:]
        for (index, slide) in manifest.slides.enumerated() {
            let listed = slide.overlays ?? []
            let usable = listed.compactMap { SafeModeOverlay($0, in: folder) }
            if usable.count < listed.count {
                PlayerLog.logger.error("safe mode: \(listed.count - usable.count) overlays skipped on slide \(index + 1)")
            }
            if !usable.isEmpty { slides[index + 1] = usable }
        }
        return slides
    }
}
