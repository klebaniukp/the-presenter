import AVFoundation
import CoreGraphics
import Foundation
import VideoToolbox

/// Makes small clips in a folder the test gives and removes. A trimmed copy of `TestMovie` of `PresenterPlayers`,
/// whose frames need no colours of their own here.
struct TestMovie {
    struct Failed: Error { let what: String }

    let folder: URL

    enum Layout { case indexLast, indexFirst, fragmentedMP4 }

    /// The first frame comes `lead` seconds after the clip begins, and with `sound` silence fills the clip from its
    /// beginning, in `soundTracks` tracks.
    func clip(frames: Int = 15, framesPerSecond: Int32 = 30, codec: AVVideoCodecType = .h264, side: Int = 64,
              layout: Layout = .indexLast, lead: Double = 0, sound: Bool = false,
              soundTracks: Int = 1) async throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).\(layout == .fragmentedMP4 ? "mp4" : "mov")")
        let writer = try AVAssetWriter(outputURL: url, fileType: layout == .fragmentedMP4 ? .mp4 : .mov)
        writer.shouldOptimizeForNetworkUse = layout == .indexFirst
        var settings: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: side, AVVideoHeightKey: side]
        if layout == .fragmentedMP4 {
            writer.movieFragmentInterval = CMTime(value: 1, timescale: 5)
            // With the hardware encoder, writing fragments fails now and then (error -16341) while anything else on
            // the Mac encodes: another test, a HEIC picture, another process. The software encoder does not.
            settings[AVVideoEncoderSpecificationKey] =
                [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        let start = CMTime(seconds: lead, preferredTimescale: 600)
        let end = start + CMTime(value: CMTimeValue(frames), timescale: framesPerSecond)
        let silence = sound ? try Self.silence(seconds: end.seconds) : nil
        let soundInputs = (0..<(sound ? soundTracks : 0)).map { _ in
            AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: silence?.formatDescription)
        }
        soundInputs.forEach(writer.add)
        guard writer.startWriting() else { throw writer.error ?? Failed(what: "start writing") }
        writer.startSession(atSourceTime: .zero)
        if let silence {
            for soundInput in soundInputs {
                guard soundInput.append(silence) else { throw writer.error ?? Failed(what: "append sound") }
                soundInput.markAsFinished()
            }
        }
        let limit = ContinuousClock.now + .seconds(10)
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData {
                guard ContinuousClock.now < limit, writer.status == .writing else {
                    throw writer.error ?? Failed(what: "writer not ready")
                }
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let buffer = Self.buffer(side: side, grey: UInt8(truncatingIfNeeded: 40 + frame * 7)) else {
                throw Failed(what: "frame")
            }
            let time = start + CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)
            guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error ?? Failed(what: "append") }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failed(what: "finish writing") }
        return url
    }

    /// Only an index: the frames stay in `url`.
    func reference(to url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let movie = AVMutableMovie()
        try movie.insertTimeRange(CMTimeRange(start: .zero, duration: try await asset.load(.duration)), of: asset,
                                  at: .zero, copySampleData: false)
        let reference = folder.appendingPathComponent("\(UUID().uuidString).mov")
        try movie.writeHeader(to: reference, fileType: .mov, options: .addMovieHeaderToDestination)
        return reference
    }

    /// Half a second of silence.
    func audioOnly() throws -> URL {
        let url = folder.appendingPathComponent("audio.wav")
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050) else {
            throw Failed(what: "audio buffer")
        }
        buffer.frameLength = 22_050 // new buffers are zeroed
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }

    private static func silence(seconds: Double) throws -> CMSampleBuffer {
        let rate = 44_100.0, count = AVAudioFrameCount(seconds * rate)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else {
            throw Failed(what: "audio buffer")
        }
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

    private static func buffer(side: Int, grey: UInt8) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, nil, &created)
        guard let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        memset(base, Int32(grey), CVPixelBufferGetBytesPerRow(buffer) * side)
        return buffer
    }
}
