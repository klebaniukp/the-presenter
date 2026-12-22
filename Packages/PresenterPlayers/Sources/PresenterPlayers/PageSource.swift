import CoreGraphics
import PresenterCore
import QuartzCore

/// Output size in pixels, each side clamped to 1...4096.
struct PixelSize: Equatable, Sendable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = min(max(width, 1), 4096)
        self.height = min(max(height, 1), 4096)
    }

    init(_ size: CGSize) {
        // `Int(_:)` traps on NaN and infinity, so clamp first; NaN fails the comparison.
        func pixels(_ value: CGFloat) -> Int { value >= 1 ? Int(min(value, 4096).rounded()) : 1 }
        self.init(width: pixels(size.width), height: pixels(size.height))
    }
}

/// The pages of one document. Conform with an actor of its own, so that nothing runs on the main thread.
/// `PagedPlayer` calls `open` once and first, and `render` once at a time.
protocol PageSource: Sendable {
    /// The page count, at least 1.
    func open() async throws(PlayerError) -> Int
    /// `page` is 1-based. The image keeps the page's proportions inside `fitting` and is fully decoded.
    func render(_ page: Int, fitting: PixelSize) async throws(PlayerError) -> CGImage
    func notes(for page: Int) async -> String?
}

/// Extra content over a page: safe mode's video overlays. Rectangles are in the layer's coordinates, origin bottom left.
@MainActor protocol PageDecoration: AnyObject {
    /// A new page is on the view; whatever belonged to the page before must go.
    func show(page: Int, on layer: CALayer, imageRect: CGRect)
    func layout(imageRect: CGRect)
    /// Starts unmuted; called on every change.
    func setMuted(_ muted: Bool)
    func stop()
}
