import CoreGraphics

/// One display. `bounds` are in window list coordinates: origin at the top left of the main display.
public struct Display: Equatable, Sendable {
    public let id: UInt32
    public let uuid: String
    public let bounds: CGRect
    public let mirrored: Bool

    public init(id: UInt32, uuid: String, bounds: CGRect, mirrored: Bool) {
        self.id = id
        self.uuid = uuid
        self.bounds = bounds
        self.mirrored = mirrored
    }
}

/// One on-screen window, in the coordinates of `Display.bounds`. A list of windows is ordered front to back.
public struct Window: Equatable, Sendable {
    public let id, pid, layer: Int
    public let bounds: CGRect
    public let alpha: Double

    public init(id: Int, pid: Int, layer: Int, bounds: CGRect, alpha: Double) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.bounds = bounds
        self.alpha = alpha
    }
}

/// The part of `display` that `bounds` covers, from 0 to 1.
func coverage(_ bounds: CGRect, of display: CGRect) -> Double {
    let area = display.width * display.height
    let overlap = display.intersection(bounds)
    guard area > 0, !overlap.isNull else { return 0 }
    return Double(overlap.width * overlap.height / area)
}

/// `bounds` in AppKit coordinates, whose origin is at the bottom left of the main display.
public func appKitFrame(_ bounds: CGRect, mainDisplayHeight: CGFloat) -> CGRect {
    CGRect(x: bounds.minX, y: mainDisplayHeight - bounds.maxY, width: bounds.width, height: bounds.height)
}
