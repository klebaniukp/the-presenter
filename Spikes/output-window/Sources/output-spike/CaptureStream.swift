// The only file that uses ScreenCaptureKit or asks about Screen Recording. Every ScreenCaptureKit call
// is behind `ScreenStream.start`, which needs a `CapturePermit`.
import AVFoundation
import AppKit
import ImageIO
import OutputWindowKit
import ScreenCaptureKit
import UniformTypeIdentifiers

struct ScreenPermission: CapturePermission {
    /// Never prompts.
    func preflight() -> Bool { CGPreflightScreenCaptureAccess() }
    /// Prompts. Only `--ask` leads here.
    func request() { _ = CGRequestScreenCaptureAccess() }
}

/// Shows the captured frames.
final class PictureView: NSView {
    let frames = AVSampleBufferDisplayLayer()

    init() {
        super.init(frame: .zero)
        frames.videoGravity = .resizeAspect
        frames.backgroundColor = CGColor(gray: 0, alpha: 1)
        // Set before `wantsLayer`: the view then hosts this layer.
        layer = frames
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
}

enum CaptureError: Error, CustomStringConvertible {
    case windowNotListed
    case system(code: Int)
    case notWritten

    var description: String {
        switch self {
        case .windowNotListed: "ScreenCaptureKit does not list the show window"
        case .system(let code): "ScreenCaptureKit error \(code)"
        case .notWritten: "the file could not be written"
        }
    }
}

@MainActor
final class ScreenStream: NSObject, CaptureStream {
    private let picture: PictureView
    private let receiver: FrameReceiver
    private var stream: SCStream?
    private var link: CADisplayLink?

    init(picture: PictureView) {
        self.picture = picture
        receiver = FrameReceiver(renderer: picture.frames.sampleBufferRenderer)
    }

    /// The clock of `displayTime` once converted, and of the display link.
    var now: Double { CACurrentMediaTime() }

    var failure: String? { receiver.failure }

    func start(windowID: Int, _ permit: CapturePermit) async throws -> PixelSize {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { Int($0.windowID) == windowID }) else {
                throw CaptureError.windowNotListed
            }
            // One window only, so our own picture cannot be in it.
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = Double(filter.pointPixelScale)
            let native = PixelSize(
                width: Int((filter.contentRect.width * scale).rounded()),
                height: Int((filter.contentRect.height * scale).rounded()))

            let configuration = SCStreamConfiguration()
            configuration.width = native.width
            configuration.height = native.height
            configuration.captureResolution = .best
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            configuration.queueDepth = 4
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB

            let stream = SCStream(filter: filter, configuration: configuration, delegate: receiver)
            try stream.addStreamOutput(
                receiver, type: .screen,
                sampleHandlerQueue: DispatchQueue(label: "output-spike.capture", qos: .userInteractive))
            self.stream = stream
            let link = picture.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
            try await stream.startCapture()
            return native
        } catch let error as CaptureError {
            stop()
            throw error
        } catch {
            stop()
            throw CaptureError.system(code: (error as NSError).code)
        }
    }

    @objc private func tick(_ link: CADisplayLink) { receiver.presented(at: link.targetTimestamp) }

    func reset() { receiver.reset() }

    @discardableResult func stop() -> [CapturedFrame] {
        link?.invalidate()
        link = nil
        // Not awaited, so that it cannot hang the run; the process ends soon anyway.
        // `@Sendable`: the handler runs off the main thread.
        stream?.stopCapture { @Sendable _ in }
        stream = nil
        return receiver.close()
    }

    func save(first: URL, last: URL) throws -> Bool {
        guard let pictures = receiver.pictures() else { return false }
        try write(pictures.first, to: first)
        try write(pictures.last, to: last)
        return true
    }

    private func write(_ pixels: Pixels, to url: URL) throws {
        // BGRA in memory, the alpha ignored.
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: pixels.data as CFData),
            let image = CGImage(
                width: pixels.size.width, height: pixels.size.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: pixels.bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: layout),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
            let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CaptureError.notWritten }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw CaptureError.notWritten }
    }
}

/// A copy of a frame's pixels, so that the stream's buffer is free again.
private struct Pixels {
    let data: Data
    let size: PixelSize
    let bytesPerRow: Int

    init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        size = PixelSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        data = Data(bytes: base, count: bytesPerRow * size.height)
    }
}

/// Gets the frames on the capture queue, hands them to the display layer and keeps their times.
///
/// Unchecked: everything that changes is only touched under `lock`.
private final class FrameReceiver: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Safe off the main thread, says its header.
    private let renderer: AVSampleBufferVideoRenderer
    private let timebase: mach_timebase_info_data_t
    private let lock = NSLock()
    private var frames: [CapturedFrame] = []
    /// Frames handed to the layer since the last display-link tick.
    private var waiting: [(index: Int, shown: Double)] = []
    private var first: Pixels?
    private var latest: CVPixelBuffer?
    private var closed = false
    private var stopped: String?

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        self.timebase = timebase
    }

    var failure: String? { lock.withLock { stopped } }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let code = (error as NSError).code
        lock.withLock { stopped = "the stream stopped with error \(code)" }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let received = CACurrentMediaTime()
        guard type == .screen, sample.isValid,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let info = attachments.first,
            let status = (info[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:))
        else { return }
        guard status == .complete, let buffer = sample.imageBuffer else {
            lock.withLock { if !closed { frames.append(CapturedFrame(complete: false, received: received)) } }
            return
        }
        let shown = (info[.displayTime] as? UInt64).map {
            machSeconds($0, numerator: timebase.numer, denominator: timebase.denom)
        }

        if !sample.sampleAttachments.isEmpty { sample.sampleAttachments[0][.displayImmediately] = true }
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)

        let size = PixelSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        // Copied outside the lock; only this queue sets `first`.
        let copy = lock.withLock { first == nil && !closed } ? Pixels(buffer) : nil
        lock.withLock {
            guard !closed else { return }
            if let shown { waiting.append((frames.count, shown)) }
            frames.append(CapturedFrame(complete: true, received: received, size: size))
            if let copy { first = copy }
            latest = buffer
        }
    }

    /// The display-link tick after the frames were handed over puts them on the display, at `time`.
    func presented(at time: Double) {
        lock.withLock {
            for (index, shown) in waiting {
                frames[index].timing = FrameTiming(shown: shown, received: frames[index].received, presented: time)
            }
            waiting.removeAll()
        }
    }

    func reset() {
        lock.withLock {
            frames.removeAll()
            waiting.removeAll()
            first = nil
            latest = nil
        }
    }

    /// Nothing is added from now on.
    func close() -> [CapturedFrame] {
        lock.withLock {
            closed = true
            return frames
        }
    }

    func pictures() -> (first: Pixels, last: Pixels)? {
        let (first, latest) = lock.withLock { (self.first, self.latest) }
        guard let first, let last = latest.flatMap(Pixels.init) else { return nil }
        return (first, last)
    }
}
