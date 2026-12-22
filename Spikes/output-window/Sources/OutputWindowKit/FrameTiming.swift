/// Times of one captured frame, in seconds on one clock.
public struct FrameTiming: Sendable {
    public let shown, received, presented: Double

    public init(shown: Double, received: Double, presented: Double) {
        self.shown = shown
        self.received = received
        self.presented = presented
    }
}
