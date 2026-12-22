import Foundation

/// The layer the captured frames are drawn on.
public protocol FrameLayer {
    associatedtype Frame
    /// Why it can take no frame; nil while it can. It may turn non-nil well after `enqueue`.
    var failure: String? { get }
    func enqueue(_ frame: Frame)
    /// Needed after a failure before it takes frames again.
    func flush()
}

public struct LayerFailures: Equatable, Sendable {
    public let count: Int
    /// The reason of the first one.
    public let first: String?

    public static let none = LayerFailures(count: 0, first: nil)

    public init(count: Int, first: String?) {
        self.count = count
        self.first = first
    }
}

/// Hands the frames to the layer and keeps their times. A frame the layer did not take gets no
/// "presented" time, and every failure is counted, also one found later. The layer cannot say which
/// frames it drew, so one failure makes all the latencies worthless (row 14).
///
/// Unchecked: the frames and every call to the layer are under `lock`. The failures have a lock of their
/// own, because the system may report one from inside such a call.
public final class FrameLog<Layer: FrameLayer>: @unchecked Sendable {
    private let layer: Layer
    private let say: @Sendable (String) -> Void
    private let lock = NSLock()
    private var frames: [CapturedFrame] = []
    /// Frames handed to the layer since the last display-link tick.
    private var waiting: [(index: Int, shown: Double)] = []
    private var closed = false
    private let failureLock = NSLock()
    private var found = LayerFailures.none

    /// `say` gets the first failure when it happens.
    public init(layer: Layer, say: @escaping @Sendable (String) -> Void) {
        self.layer = layer
        self.say = say
    }

    /// Since the start: `reset` keeps them.
    public var failures: LayerFailures { failureLock.withLock { found } }

    /// A failure reported from outside, such as by a notification.
    public func failed(_ reason: String) {
        let isFirst = failureLock.withLock {
            found = LayerFailures(count: found.count + 1, first: found.first ?? reason)
            return found.count == 1
        }
        if isFirst { say("The display layer failed: \(reason). Row 14 will not be measured.") }
    }

    /// An idle, blank or suspended frame: nothing to draw.
    public func idle(received: Double) {
        lock.withLock {
            if !closed { frames.append(CapturedFrame(complete: false, received: received)) }
        }
    }

    /// A complete frame. False after `close`: the frame was dropped.
    @discardableResult
    public func receive(_ frame: Layer.Frame, received: Double, shown: Double?, size: PixelSize) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            // An earlier frame may have failed it since.
            checkLayer()
            layer.enqueue(frame)
            let taken = !checkLayer()
            if taken, let shown { waiting.append((frames.count, shown)) }
            frames.append(CapturedFrame(complete: true, received: received, size: size))
            return true
        }
    }

    /// The display-link tick after the frames were handed over puts them on the display, at `time`.
    public func presented(at time: Double) {
        lock.withLock {
            guard !closed else { return }
            checkLayer()
            for (index, shown) in waiting {
                frames[index].timing = FrameTiming(shown: shown, received: frames[index].received, presented: time)
            }
            waiting.removeAll()
        }
    }

    /// Forgets the frames, not the failures.
    public func reset() {
        lock.withLock {
            frames.removeAll()
            waiting.removeAll()
        }
    }

    /// Looks at the layer once more; nothing is added from now on. Again, it returns the same.
    public func close() -> [CapturedFrame] {
        lock.withLock {
            if !closed {
                checkLayer()
                closed = true
            }
            return frames
        }
    }

    /// True after a failure: counted, the waiting frames get no time, and the layer is flushed. Only
    /// under `lock`.
    @discardableResult
    private func checkLayer() -> Bool {
        guard let reason = layer.failure else { return false }
        failed(reason)
        waiting.removeAll()
        layer.flush()
        return true
    }
}
