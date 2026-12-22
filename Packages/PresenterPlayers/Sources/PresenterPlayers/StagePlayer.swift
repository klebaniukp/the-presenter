import AppKit
import PresenterCore

/// A player that draws its own picture, for the output window to host.
@MainActor public protocol StagePlayer: Player {
    /// The same object for the player's whole life. Works without a window, at any size.
    var view: NSView { get }
    /// On display change. Renders again and keeps the old picture meanwhile.
    func setOutputPixelSize(_ size: CGSize)
    /// What is visible now, for curtain and freeze stills. Nil before the first picture.
    func currentFrame() -> CGImage?
    /// A thumbnail; nil if the slide does not exist or cannot be read.
    func image(for slide: Int, maxPixelSize: Int) async -> CGImage?
}
