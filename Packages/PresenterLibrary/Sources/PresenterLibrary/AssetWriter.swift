import CoreGraphics
import Foundation
import ImageIO
import os
import PresenterCore
import PresenterPlayers
import UniformTypeIdentifiers

/// What the asset writer asks of a player. The real ones are `PagedPlayer` and `VideoPlayer`.
@MainActor protocol DrawingPlayer: AnyObject, Sendable {
    var isMuted: Bool { get set }
    var slideCount: Int? { get }
    func preload() async throws(PlayerError)
    func image(for slide: Int, maxPixelSize: Int) async -> CGImage?
    func notes(for slide: Int) async -> String?
    func stop()
}

extension PagedPlayer: DrawingPlayer {}
extension VideoPlayer: DrawingPlayer {}

/// Draws a PDF, images or a video through the real players, without a window, checks what comes out and writes into
/// `job.work`: `thumbs/` with a JPEG per slide and, for a PDF and a video, `safe/` with its manifest.
///
/// Each folder is filled under another name and renamed when it is as the outcome says, so a run that ends early
/// leaves neither. `safe` is `.folder` only with every slide in it; `thumbnailCount` says how many thumbnails there
/// are, from slide 1 on.
///
/// The main actor only makes, calls and stops the player, which draws on queues of its own. Scaling, encoding and
/// writing run on a utility queue.
struct AssetWriter: Sendable {
    typealias MakePlayer = @MainActor @Sendable (ItemKind, URL, PDFNotesPlacement?, LibraryLimits) -> any DrawingPlayer

    /// Of the thread that draws PDF pages here: below the show's own player, which may be playing meanwhile.
    static let drawingQoS = DispatchQoS.utility

    var limits = LibraryLimits()
    var abandoned = AbandonedWork.shared
    var makePlayer: MakePlayer = AssetWriter.player
    var freeSpace: @Sendable (URL) throws -> Int64 = FileCopier.freeSpace
    var listImages: @Sendable (URL) -> [URL] = { (try? PagedPlayer.imageFiles(in: $0)) ?? [] }
    var inspectImage: @Sendable (URL, LibraryLimits) -> [PreflightIssue] = checkImage
    var writeAsset: @Sendable (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }

    /// For PDF, images and video. Of the other kinds nothing is checked here.
    func process(_ job: ProcessingJob) async throws(CancellationError) -> ProcessingOutcome {
        var found: [PreflightIssue] = []
        switch job.kind {
        case .pdf, .images: break
        case .video:
            found = await checkVideo(job.content, limits: limits, abandoned: abandoned)
            try checkCancellation() // a cancelled check finds nothing, which is not the same as a good file
            if found.contains(.checkTimeout) { return outcome(found, isComplete: false) }
        case .powerpoint, .keynote, .html: return outcome([], isComplete: false)
        }

        let folders = AssetFolders(work: job.work, limits: limits, freeSpace: freeSpace, writeAsset: writeAsset)
        defer { folders.discardUnpublished() }
        let player = await makePlayer(job.kind, job.content, job.pdfNotes, limits)
        await Self.mute(player)
        do {
            let result = job.kind == .video
                ? try await video(job, player, found, folders)
                : try await deck(job, player, folders)
            await player.stop()
            return result
        } catch {
            await player.stop()
            throw error
        }
    }

    @MainActor static func player(kind: ItemKind, url: URL, notes: PDFNotesPlacement?,
                                  limits: LibraryLimits) -> any DrawingPlayer {
        // `preload` draws the first two pages at this size; the pictures that are kept are asked for one by one.
        let size = CGSize(width: limits.thumbnailSide, height: limits.thumbnailSide)
        return switch kind {
        case .video: VideoPlayer(url: url)
        case .images: PagedPlayer.images(url: url, outputSize: size)
        case .pdf, .powerpoint, .keynote, .html:
            PagedPlayer.pdf(url: url, outputSize: size, notes: notes, qos: drawingQoS)
        }
    }

    // MARK: PDF and images

    private func deck(_ job: ProcessingJob, _ player: any DrawingPlayer,
                      _ folders: AssetFolders) async throws(CancellationError) -> ProcessingOutcome {
        guard let failure = try await within(limits.openSeconds, { await Self.preload(player) }) else {
            return outcome([.checkTimeout], isComplete: false)
        }
        // With a slide count the document is open, and only its start slide failed.
        guard let count = await player.slideCount else {
            return outcome([failure == .passwordProtected ? PageCheck.filePassword : .fileDamaged], isComplete: true)
        }

        let pages = min(count, limits.slides)
        var files: [URL] = []
        if job.kind == .images {
            let content = job.content
            guard let listed = try await offMain({ [listImages] _ in listImages(content) }) else {
                return outcome([.checkTimeout], isComplete: false)
            }
            files = listed
        }
        // Before the slides, so that a deck whose time runs out still has the warning.
        var active = PDFActiveContent()
        if job.kind == .pdf {
            let content = job.content
            active = try await offMain { [limits] probe in
                PDFActiveContent.scan(content, pages: pages, limits: limits, probe: probe)
            } ?? PDFActiveContent(isComplete: false)
        }
        var writesSafe = job.kind == .pdf && count <= limits.slides && folders.create(.safe)
        var writesThumbnails = folders.create(.thumbnails)
        var thumbnails = 0
        var manifest: [SafeModeManifest.Slide] = []
        var check = PageCheck()
        var stopped: PreflightIssue? // why the slides after some point were not looked at
        var noteBytesLeft = limits.deckNoteBytes
        let side = limits.safeSide
        let deadline = ContinuousClock.now + .seconds(limits.deckSeconds)

        for slide in 1...max(1, pages) {
            try checkCancellation()
            guard ContinuousClock.now < deadline else {
                stopped = PageCheck.partlyPrepared
                break
            }
            var seen = PageCheck.Slide()
            if files.indices.contains(slide - 1) {
                let file = files[slide - 1]
                guard let issues = try await offMain({ [limits, inspectImage] _ in inspectImage(file, limits) }) else {
                    stopped = .checkTimeout
                    break
                }
                seen.fileIssues = issues
            }
            let began = ContinuousClock.now
            guard let drawn = try await within(limits.pageSeconds, { await player.image(for: slide, maxPixelSize: side) })
            else {
                stopped = .checkTimeout
                break
            }
            seen.seconds = (ContinuousClock.now - began) / .seconds(1)
            var notes: String?
            if job.kind == .pdf {
                guard let text = try await within(limits.pageSeconds, { await player.notes(for: slide) }) else {
                    stopped = .checkTimeout
                    break
                }
                if let text {
                    let kept = PageCheck.shortened(text, to: min(limits.slideNoteBytes, noteBytesLeft))
                    noteBytesLeft -= kept.utf8.count
                    notes = kept.isEmpty ? nil : kept
                    seen.hasComment = true
                    seen.hasCutNotes = kept.utf8.count < text.utf8.count
                }
            }
            let name = LibraryPaths.slideName(slide)
            let written = try await write(drawn, as: name, thumbnail: writesThumbnails, safe: writesSafe, folders)
            seen.pixels = drawn.map { CGSize(width: $0.width, height: $0.height) }
            seen.isWhite = written.isWhite
            check.add(seen)

            writesThumbnails = writesThumbnails && written.thumbnail
            if writesThumbnails { thumbnails += 1 }
            writesSafe = writesSafe && written.safe
            if writesSafe { manifest.append(SafeModeManifest.Slide(image: name, notes: notes)) }
            job.progress(Double(slide) / Double(pages))
        }
        try checkCancellation()

        var safe = SafePlacement.none
        var safeSlides = 0
        if job.kind == .images {
            safe = .content // the images are the slides
            safeSlides = count
        } else if writesSafe, stopped == nil, check.hasReadableSlide,
                  try await write(manifest, folders), folders.publish(.safe) {
            safe = .folder
            safeSlides = manifest.count
        }
        if thumbnails > 0, !folders.publish(.thumbnails) { thumbnails = 0 }

        var issues = check.issues(kind: job.kind, pdfNotes: job.pdfNotes, total: count, limits: limits)
        if let stopped { issues.append(stopped) }
        if job.kind == .pdf, safe == .none { issues.append(PageCheck.assetsMissing) }
        issues += active.issues
        let isComplete = stopped == nil && check.slides.count == count && active.isComplete
        return outcome(issues, isComplete: isComplete, slideCount: count,
                       safe: safe, safeSlideCount: safeSlides, thumbnailCount: thumbnails)
    }

    // MARK: Video

    /// `found` is what `checkVideo` said of the file.
    private func video(_ job: ProcessingJob, _ player: any DrawingPlayer, _ found: [PreflightIssue],
                       _ folders: AssetFolders) async throws(CancellationError) -> ProcessingOutcome {
        var issues = found
        guard let failure = try await within(limits.openSeconds, { await Self.preload(player) }) else {
            return outcome(issues + [.checkTimeout], isComplete: false)
        }
        if let failure {
            // The file check has mostly said why already.
            if !issues.contains(where: { $0.severity == .red }) {
                issues.append(failure == .tooSlow ? .checkTimeout : .videoUnplayable)
            }
            return outcome(issues, isComplete: failure != .tooSlow)
        }
        let side = limits.safeSide
        guard let still = try await within(limits.pageSeconds, { await player.image(for: 1, maxPixelSize: side) }) else {
            return outcome(issues + [.checkTimeout, PageCheck.assetsMissing], isComplete: false, slideCount: 1)
        }

        var safe = SafePlacement.none
        var thumbnails = 0
        if let still {
            let name = LibraryPaths.slideName(1)
            let writesSafe = folders.create(.safe)
            let writesThumbnail = folders.create(.thumbnails)
            let written = try await write(still, as: name, thumbnail: writesThumbnail, safe: writesSafe, folders)
            if written.safe, try await write([SafeModeManifest.Slide(image: name)], folders), folders.publish(.safe) {
                safe = .folder
            }
            if written.thumbnail, folders.publish(.thumbnails) { thumbnails = 1 }
        }
        if safe == .none { issues.append(PageCheck.assetsMissing) }
        try checkCancellation()
        job.progress(1)
        return outcome(issues, isComplete: true, slideCount: 1, safe: safe, safeSlideCount: safe == .none ? 0 : 1,
                       thumbnailCount: thumbnails)
    }

    // MARK: Writing

    private struct Written: Sendable {
        var isWhite = false
        var thumbnail = false
        var safe = false
    }

    /// The files of one slide. A slide that cannot be drawn is written black, so that the numbering holds.
    private func write(_ drawn: CGImage?, as name: String, thumbnail: Bool, safe: Bool,
                       _ folders: AssetFolders) async throws(CancellationError) -> Written {
        let written = try await offMain { [limits] probe in
            var written = Written()
            guard let picture = drawn ?? AssetImage.black(width: limits.thumbnailSide),
                  let small = AssetImage.thumbnail(of: picture, side: limits.thumbnailSide, white: limits.whiteLevel)
            else { return written }
            written.isWhite = drawn != nil && small.isWhite
            if thumbnail, let data = AssetImage.jpeg(small.image, quality: limits.thumbnailQuality) {
                written.thumbnail = folders.add(data, as: name, to: .thumbnails, probe)
            }
            if safe, let data = AssetImage.jpeg(picture, quality: limits.safeQuality) {
                written.safe = folders.add(data, as: name, to: .safe, probe)
            }
            return written
        }
        return written ?? Written()
    }

    private func write(_ slides: [SafeModeManifest.Slide],
                       _ folders: AssetFolders) async throws(CancellationError) -> Bool {
        let written = try await offMain { probe in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(SafeModeManifest(slides: slides)) else { return false }
            return folders.add(data, as: SafeModeManifest.fileName, to: .safe, probe)
        }
        return written ?? false
    }

    // MARK: Helpers

    @MainActor private static func mute(_ player: any DrawingPlayer) { player.isMuted = true }

    @MainActor private static func preload(_ player: any DrawingPlayer) async -> PlayerError? {
        do throws(PlayerError) {
            try await player.preload()
            return nil
        } catch {
            return error
        }
    }

    /// What a player answers within `seconds`; nil when time is up.
    private func within<Value: Sendable>(
        _ seconds: TimeInterval, _ work: @escaping @Sendable () async -> Value
    ) async throws(CancellationError) -> Value? {
        do {
            let value = try await withDeadline(seconds: seconds, abandoned: abandoned, work)
            try checkCancellation()
            return value
        } catch BlockingError.timedOut {
            return nil
        } catch {
            throw CancellationError() // `work` throws nothing
        }
    }

    /// Blocking work on a utility queue; nil when it takes longer than a page may.
    private func offMain<Value: Sendable>(
        _ work: @escaping @Sendable (BlockingProbe) -> Value
    ) async throws(CancellationError) -> Value? {
        do {
            return try await runBlocking(stall: limits.pageSeconds, abandoned: abandoned, work)
        } catch BlockingError.stalled {
            return nil
        } catch {
            throw CancellationError() // `work` throws nothing
        }
    }

    private func checkCancellation() throws(CancellationError) {
        if Task.isCancelled { throw CancellationError() }
    }

    private func outcome(_ issues: [PreflightIssue], isComplete: Bool, slideCount: Int? = nil,
                         safe: SafePlacement = .none, safeSlideCount: Int = 0,
                         thumbnailCount: Int = 0) -> ProcessingOutcome {
        ProcessingOutcome(report: PreflightReport(issues: issues, isComplete: isComplete), slideCount: slideCount,
                          safe: safe, safeSlideCount: safeSlideCount, thumbnailCount: thumbnailCount)
    }
}

/// `safe/` and `thumbs/` of one run, under names of their own until they are published. Folders 0700, files 0600.
private final class AssetFolders: Sendable {
    enum Folder: String, CaseIterable {
        case safe, thumbnails

        var name: String { self == .safe ? LibraryPaths.safeName : LibraryPaths.thumbnailsName }
    }

    private let work: URL
    private let limits: LibraryLimits
    private let freeSpace: @Sendable (URL) throws -> Int64
    private let writeAsset: @Sendable (FileHandle, Data) throws -> Void
    private let bytes = OSAllocatedUnfairLock(initialState: Int64(0)) // written by this run

    init(work: URL, limits: LibraryLimits, freeSpace: @escaping @Sendable (URL) throws -> Int64,
         writeAsset: @escaping @Sendable (FileHandle, Data) throws -> Void) {
        self.work = work
        self.limits = limits
        self.freeSpace = freeSpace
        self.writeAsset = writeAsset
    }

    func create(_ folder: Folder) -> Bool {
        guard mkdir(path(partial(folder)), 0o700) == 0 else { return failed("folder not made", errno) }
        return true
    }

    /// A new file. False if it would pass the limit of an entry or the space kept free, or cannot be written.
    func add(_ data: Data, as name: String, to folder: Folder, _ probe: BlockingProbe) -> Bool {
        guard !probe.isCancelled else { return false }
        let size = Int64(data.count)
        guard bytes.withLock({ $0 }) + size <= limits.assetBytes,
              let free = try? freeSpace(work), free - size >= limits.freeBytes else {
            LibraryLog.logger.error("asset not written: no room for \(size) bytes")
            return false
        }
        let file = path(partial(folder).appendingPathComponent(name, isDirectory: false))
        let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return failed("asset not made", errno) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try writeAsset(handle, data)
            try handle.synchronize()
            try handle.close()
        } catch {
            unlink(file)
            return failed("asset not written", Int32(clamping: (error as NSError).code))
        }
        bytes.withLock { $0 += size }
        return true
    }

    /// Gives the folder its own name. Until then nothing takes it for a finished set.
    func publish(_ folder: Folder) -> Bool {
        let descriptor = open(path(partial(folder)), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return failed("folder not opened", errno) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { return failed("folder not synced", errno) }
        let final = work.appendingPathComponent(folder.name, isDirectory: true)
        guard rename(path(partial(folder)), path(final)) == 0 else { return failed("folder not renamed", errno) }
        return true
    }

    func discardUnpublished() {
        for folder in Folder.allCases { try? FileManager.default.removeItem(at: partial(folder)) }
    }

    private func partial(_ folder: Folder) -> URL {
        work.appendingPathComponent("\(folder.name).partial", isDirectory: true)
    }

    private func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    private func failed(_ what: String, _ code: Int32) -> Bool {
        LibraryLog.logger.error("\(what, privacy: .public): error \(code)")
        return false
    }
}

/// Pictures for the asset folders. All of it blocks.
private enum AssetImage {
    /// `image` with its longest side at most `side`, on black as the stage shows it, and whether all of it is white.
    static func thumbnail(of image: CGImage, side: Int, white: UInt8) -> (image: CGImage, isWhite: Bool)? {
        let scale = min(1, Double(side) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = context(width: width, height: height), let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = UnsafeRawBufferPointer(start: data, count: width * height * 4)
        // Red, green, blue and a byte that is not used.
        let isWhite = stride(from: 0, to: pixels.count, by: 4).allSatisfy {
            pixels[$0] >= white && pixels[$0 + 1] >= white && pixels[$0 + 2] >= white
        }
        guard let small = context.makeImage() else { return nil }
        return (small, isWhite)
    }

    /// A 16:9 black picture.
    static func black(width: Int) -> CGImage? {
        context(width: max(1, width), height: max(1, width * 9 / 16))?.makeImage()
    }

    static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// sRGB, black.
    private static func context(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
}
