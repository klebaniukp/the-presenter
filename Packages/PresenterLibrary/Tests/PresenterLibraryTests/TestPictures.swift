import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

/// The same numbers on every run.
struct SeededNumbers: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// `data` with a few bytes changed, one time in four also cut.
func mutated(_ data: Data, using numbers: inout SeededNumbers) -> Data {
    var bytes = [UInt8](data)
    for _ in 0..<Int.random(in: 1...8, using: &numbers) {
        let index = Int.random(in: bytes.indices, using: &numbers)
        // Half of the time an extreme value: that is what breaks lengths.
        let extremes: [UInt8] = [0, 1, 7, 0x7F, 0x80, 0xFF]
        bytes[index] = Bool.random(using: &numbers) ? extremes[Int.random(in: extremes.indices, using: &numbers)]
            : UInt8.random(in: .min ... .max, using: &numbers)
    }
    if Int.random(in: 0..<4, using: &numbers) == 0 {
        bytes.removeLast(Int.random(in: 0..<bytes.count, using: &numbers))
    }
    return Data(bytes)
}

/// Picture files made on the spot.
enum TestPictures {
    struct Failed: Error {}

    /// A picture of noise, so that it packs badly and a cut falls into its data.
    static func picture(width: Int = 128, height: Int = 128, bits: Int = 8, space: CFString = CGColorSpace.sRGB,
                        alpha: CGImageAlphaInfo = .noneSkipLast) throws -> CGImage {
        guard let space = CGColorSpace(name: space),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0,
                                      space: space, bitmapInfo: alpha.rawValue),
              let data = context.data else { throw Failed() }
        var numbers = SeededNumbers(state: 7)
        let bytes = UnsafeMutableRawBufferPointer(start: data, count: context.bytesPerRow * height)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max, using: &numbers) }
        guard let image = context.makeImage() else { throw Failed() }
        return image
    }

    /// An image file of `pictures`, in memory.
    static func file(_ type: UTType, pictures: [CGImage]? = nil) throws -> Data {
        let pictures = try pictures ?? [picture()]
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, pictures.count, nil) else {
            throw Failed()
        }
        for picture in pictures { CGImageDestinationAddImage(destination, picture, nil) }
        guard CGImageDestinationFinalize(destination) else { throw Failed() }
        return data as Data
    }

    /// The smallest WebP there is, one pixel: ImageIO reads WebP but does not write it.
    static func webP() throws -> Data {
        guard let data = Data(base64Encoded: "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==") else { throw Failed() }
        return data
    }

    /// A PNG whose header claims a size for which there is no data. ImageIO gives no size at all when the data is
    /// much too short for the header, so there are 200,000 bytes of it.
    static func pngClaiming(width: UInt32, height: UInt32) -> Data {
        func bytes(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        func chunk(_ type: String, _ content: [UInt8]) -> [UInt8] {
            let body = Array(type.utf8) + content
            let checksum = body.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
            return bytes(UInt32(content.count)) + body + bytes(UInt32(truncatingIfNeeded: checksum))
        }
        let header = bytes(width) + bytes(height) + [8, 2, 0, 0, 0] // 8 bits, RGB
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header)
            + chunk("IDAT", [0x78, 0x9C] + [UInt8](repeating: 0, count: 200_000)) + chunk("IEND", []))
    }
}

/// Writes `data` as a new file of `folder`.
func file(_ data: Data, in folder: URL, as fileExtension: String = "bin") throws -> URL {
    let url = folder.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
    try data.write(to: url)
    return url
}
