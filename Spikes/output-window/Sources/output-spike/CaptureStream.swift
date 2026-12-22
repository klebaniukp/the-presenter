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

/// Pixels per point of the display, from its current mode: independent of ScreenCaptureKit.
func pixelScale(of display: UInt32) -> Double? {
    guard let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 else { return nil }
    return Double(mode.pixelWidth) / Double(mode.width)
}

/// The display layer's renderer, as `FrameLog` sees it.
private struct RendererLayer: FrameLayer {
    /// Safe off the main thread, says its header. `FrameLog` calls it from one thread at a time.
    let renderer: AVSampleBufferVideoRenderer

    var failure: String? {
        guard renderer.status == .failed || renderer.requiresFlushToResumeDecoding else { return nil }
        guard let error = renderer.error as NSError? else { return "it asks to be flushed" }
        return "renderer error \(error.code)"
    }

    func enqueue(_ frame: CMSampleBuffer) { renderer.enqueue(frame) }
    func flush() { renderer.flush() }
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
    private var decodeFailures: (any NSObjectProtocol)?

    init(picture: PictureView) {
        self.picture = picture
        let renderer = picture.frames.sampleBufferRenderer
        let log = FrameLog(layer: RendererLayer(renderer: renderer), say: { print($0) })
        receiver = FrameReceiver(log: log)
        super.init()
        // A frame can fail after `enqueue` has returned. `@Sendable`: posted from any thread.
        decodeFailures = NotificationCenter.default.addObserver(
            forName: AVSampleBufferVideoRenderer.didFailToDecodeNotification, object: renderer, queue: nil
        ) { @Sendable note in
            let error = note.userInfo?[AVSampleBufferVideoRenderer.didFailToDecodeNotificationErrorKey]
            log.failed("decode error \((error as? NSError)?.code ?? 0)")
        }
    }

    /// The clock of `displayTime` once converted, and of the display link.
    var now: Double { CACurrentMediaTime() }

    var failure: String? { receiver.failure }

    var layerFailures: LayerFailures { receiver.log.failures }

    func start(windowID: Int, _ permit: CapturePermit) async throws {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: { Int($0.windowID) == windowID }) else {
                throw CaptureError.windowNotListed
            }
            // One window only, so our own picture cannot be in it.
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = Double(filter.pointPixelScale)
            // What the stream is asked for. Row 15 does not compare with this.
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
        } catch let error as CaptureError {
            stop()
            throw error
        } catch {
            stop()
            throw CaptureError.system(code: (error as NSError).code)
        }
    }

    @objc private func tick(_ link: CADisplayLink) { receiver.log.presented(at: link.targetTimestamp) }

    func reset() { receiver.reset() }

    @discardableResult func stop() -> [CapturedFrame] {
        link?.invalidate()
        link = nil
        // Not awaited, so that it cannot hang the run; the process ends soon anyway.
        // `@Sendable`: the handler runs off the main thread.
        stream?.stopCapture { @Sendable _ in }
        stream = nil
        let frames = receiver.log.close()
        if let decodeFailures { NotificationCenter.default.removeObserver(decodeFailures) }
        decodeFailures = nil
        return frames
    }

    func save(_ frame: KeptFrame, to url: URL) throws -> Bool {
        guard let pixels = receiver.picture(frame) else { return false }
        try write(pixels, to: url)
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

/// Gets the frames on the capture queue, passes them to the log and keeps two pictures.
///
/// Unchecked: everything that changes is only touched under `lock`.
private final class FrameReceiver: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let log: FrameLog<RendererLayer>
    private let timebase: mach_timebase_info_data_t
    private let lock = NSLock()
    private var first: Pixels?
    private var latest: CVPixelBuffer?
    private var stopped: String?

    init(log: FrameLog<RendererLayer>) {
        self.log = log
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
        guard status == .complete, let buffer = sample.imageBuffer else { return log.idle(received: received) }
        let shown = (info[.displayTime] as? UInt64).map {
            machSeconds($0, numerator: timebase.numer, denominator: timebase.denom)
        }

        if !sample.sampleAttachments.isEmpty { sample.sampleAttachments[0][.displayImmediately] = true }
        let size = PixelSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        // Copied outside the lock; only this queue sets `first`.
        let copy = lock.withLock { first == nil } ? Pixels(buffer) : nil
        lock.withLock {
            guard log.receive(sample, received: received, shown: shown, size: size) else { return }
            if let copy { first = copy }
            latest = buffer
        }
    }

    func reset() {
        lock.withLock {
            log.reset()
            first = nil
            latest = nil
        }
    }

    func picture(_ frame: KeptFrame) -> Pixels? {
        let (first, latest) = lock.withLock { (self.first, self.latest) }
        return frame == .first ? first : latest.flatMap(Pixels.init)
    }
}
