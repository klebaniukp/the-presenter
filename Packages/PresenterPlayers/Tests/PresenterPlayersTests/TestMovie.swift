import AVFoundation
import CoreGraphics
import Foundation
import VideoToolbox

/// Makes small H.264 clips and other media files in a folder of its own, which `remove()` deletes.
struct TestMovie {
    struct Failed: Error { let what: String }

    static let framesPerSecond = 30
    /// Frame n (from 0) of a counting clip has a colour that encodes n.
    static let maxFrames = 26

    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("VideoPlayerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Frame colours

    /// Base 3 in red, green and blue. Counting starts at 1, so no frame is black.
    static func colour(_ frame: Int) -> Pixel {
        func level(_ digit: Int) -> UInt8 { [0, 128, 255][digit % 3] }
        let code = frame + 1
        return Pixel(red: level(code), green: level(code / 3), blue: level(code / 9))
    }

    /// The frame number a picture shows, read from its middle; nil for black.
    static func frame(in image: CGImage) -> Int? {
        guard let pixels = PixelReader(image) else { return nil }
        return frame(of: pixels[image.width / 2, image.height / 2])
    }

    static func frame(of pixel: Pixel) -> Int? {
        // Video colours come back up to 75 off; the levels are 127 apart and shift upwards.
        func digit(_ value: UInt8) -> Int { value < 90 ? 0 : value < 200 ? 1 : 2 }
        let code = digit(pixel.red) + 3 * digit(pixel.green) + 9 * digit(pixel.blue)
        return code == 0 ? nil : code - 1
    }

    // MARK: Files

    enum Layout { case indexLast, indexFirst, fragmentedMP4 }

    /// `frames` frames at 30 per second, each in its own colour. The first comes `lead` seconds after the clip begins,
    /// and with `sound` silence fills the clip from its beginning.
    func counting(frames: Int, layout: Layout = .indexLast, lead: Double = 0, sound: Bool = false,
                  transform: CGAffineTransform = .identity) async throws -> URL {
        try await write(frames: frames, width: 64, height: 64, transform: transform, layout: layout, lead: lead, sound: sound) {
            TestImages.solid(Self.colour($0), width: 64, height: 64)
        }
    }

    /// Only an index: the frames stay in `url`.
    func reference(to url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let movie = AVMutableMovie()
        try movie.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)), of: asset, at: .zero,
                                  copySampleData: false)
        let reference = folder.appendingPathComponent("\(UUID().uuidString).mov")
        try movie.writeHeader(to: reference, fileType: .mov, options: .addMovieHeaderToDestination)
        return reference
    }

    /// Red, green, blue and white quarters, stored 64 x 32 with a transform that turns them for display.
    func fourColours(frames: Int, transform: CGAffineTransform) async throws -> URL {
        try await write(frames: frames, width: 64, height: 32, transform: transform) { _ in
            TestImages.fourColours(width: 64, height: 32)
        }
    }

    func garbage() throws -> URL {
        let url = folder.appendingPathComponent("garbage.mov")
        try Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 256) }).write(to: url)
        return url
    }

    /// The first `share` of another file.
    func truncated(_ url: URL, share: Double) throws -> URL {
        let data = try Data(contentsOf: url)
        return try write(data.prefix(Int(Double(data.count) * share)))
    }

    /// Only the index is left of a file that has it at the front.
    func truncatedBeforeTheFirstFrame(_ url: URL) throws -> URL {
        let data = try Data(contentsOf: url)
        guard let frames = data.range(of: Data("mdat".utf8)) else { throw Failed(what: "no frames") }
        return try write(data.prefix(upTo: frames.upperBound))
    }

    private func write(_ data: Data) throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).mov")
        try data.write(to: url)
        return url
    }

    /// Half a second of silence.
    func audioOnly() throws -> URL {
        let url = folder.appendingPathComponent("audio.wav")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050) else { throw Failed(what: "audio buffer") }
        buffer.frameLength = 22_050 // new buffers are zeroed
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }

    private func write(frames: Int, width: Int, height: Int, transform: CGAffineTransform, layout: Layout = .indexLast,
                       lead: Double = 0, sound: Bool = false, picture: (Int) -> CGImage?) async throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).\(layout == .fragmentedMP4 ? "mp4" : "mov")")
        let writer = try AVAssetWriter(outputURL: url, fileType: layout == .fragmentedMP4 ? .mp4 : .mov)
        writer.shouldOptimizeForNetworkUse = layout == .indexFirst
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ]
        if layout == .fragmentedMP4 {
            writer.movieFragmentInterval = CMTime(value: 1, timescale: 5)
            // With the hardware encoder, writing fragments fails now and then (error -16341) while anything else on
            // the Mac encodes: another test, a HEIC picture, another process. The software encoder does not.
            settings[AVVideoEncoderSpecificationKey] =
                [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        let start = CMTime(seconds: lead, preferredTimescale: 600)
        let end = start + CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(Self.framesPerSecond))
        let silence = sound ? try Self.silence(seconds: end.seconds) : nil
        let soundInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: silence?.formatDescription)
        if sound { writer.add(soundInput) }
        guard writer.startWriting() else { throw writer.error ?? Failed(what: "start writing") }
        writer.startSession(atSourceTime: .zero)
        if let silence {
            guard soundInput.append(silence) else { throw writer.error ?? Failed(what: "append sound") }
            soundInput.markAsFinished()
        }
        let limit = ContinuousClock.now + .seconds(10)
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData {
                guard ContinuousClock.now < limit, writer.status == .writing else { throw writer.error ?? Failed(what: "writer not ready") }
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let image = picture(frame), let buffer = Self.buffer(image) else { throw Failed(what: "frame") }
            let time = start + CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(Self.framesPerSecond))
            guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error ?? Failed(what: "append") }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failed(what: "finish writing") }
        return url
    }

    private static func silence(seconds: Double) throws -> CMSampleBuffer {
        let rate = 44_100.0, count = AVAudioFrameCount(seconds * rate)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw Failed(what: "audio buffer") }
        buffer.frameLength = count
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: CMItemCount(count), presentationTimeStamp: .zero,
            packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
            bufferList: buffer.audioBufferList) == noErr else { throw Failed(what: "sound") }
        return sample
    }

    private static func buffer(_ image: CGImage) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &created)
        guard let buffer = created, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: space, bitmapInfo: info) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}
