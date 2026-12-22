import CoreGraphics
import Foundation
import QuartzCore

struct Pixel: Equatable, CustomStringConvertible {
    var red: UInt8, green: UInt8, blue: UInt8
    static let black = Pixel(red: 0, green: 0, blue: 0)
    static let white = Pixel(red: 255, green: 255, blue: 255)
    static let red = Pixel(red: 255, green: 0, blue: 0)
    static let green = Pixel(red: 0, green: 255, blue: 0)
    static let blue = Pixel(red: 0, green: 0, blue: 255)
    var description: String { "(\(red), \(green), \(blue))" }

    func isClose(to other: Pixel, tolerance: Int = 3) -> Bool {
        func near(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a) - Int(b)) <= tolerance }
        return near(red, other.red) && near(green, other.green) && near(blue, other.blue)
    }
}

enum TestImages {
    static func context(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Quarters: red top left, green top right, blue bottom left, white bottom right.
    static func fourColours(width: Int, height: Int) -> CGImage? {
        quarters(width: width, height: height, topLeft: .red, topRight: .green, bottomLeft: .blue, bottomRight: .white)
    }

    static func solid(_ pixel: Pixel, width: Int, height: Int) -> CGImage? {
        quarters(width: width, height: height, topLeft: pixel, topRight: pixel, bottomLeft: pixel, bottomRight: pixel)
    }

    private static func quarters(width: Int, height: Int, topLeft: Pixel, topRight: Pixel, bottomLeft: Pixel,
                                 bottomRight: Pixel) -> CGImage? {
        guard let context = context(width: width, height: height) else { return nil }
        let halfWidth = width / 2, halfHeight = height / 2
        // Core Graphics counts from the bottom left.
        for (pixel, x, y) in [(bottomLeft, 0, 0), (bottomRight, halfWidth, 0), (topLeft, 0, halfHeight), (topRight, halfWidth, halfHeight)] {
            context.setFillColor(CGColor(srgbRed: CGFloat(pixel.red) / 255, green: CGFloat(pixel.green) / 255,
                                         blue: CGFloat(pixel.blue) / 255, alpha: 1))
            context.fill(CGRect(x: x, y: y, width: width - halfWidth, height: height - halfHeight))
        }
        return context.makeImage()
    }
}

/// Reads pixels with the origin at the top left.
struct PixelReader {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(width: Int, height: Int, draw: (CGContext) -> Void) {
        guard let context = TestImages.context(width: width, height: height) else { return nil }
        draw(context)
        guard let data = context.data else { return nil }
        self.width = width
        self.height = height
        bytes = [UInt8](UnsafeRawBufferPointer(start: data, count: width * height * 4))
    }

    init?(_ image: CGImage) {
        self.init(width: image.width, height: image.height) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// Transparent where the layer draws nothing, which reads as magenta so that it never passes for black.
    @MainActor init?(layer: CALayer) {
        let size = layer.bounds.size
        self.init(width: Int(size.width), height: Int(size.height)) {
            $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
            $0.fill(CGRect(origin: .zero, size: size))
            layer.render(in: $0)
        }
    }

    subscript(x: Int, y: Int) -> Pixel {
        let start = (y * width + x) * 4
        return Pixel(red: bytes[start], green: bytes[start + 1], blue: bytes[start + 2])
    }
}
