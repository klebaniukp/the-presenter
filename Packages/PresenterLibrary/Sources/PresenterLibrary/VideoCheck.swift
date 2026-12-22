import AVFoundation
import Foundation
import VideoToolbox

extension PreflightIssue {
    static let checkTimeout = PreflightIssue(
        id: "check.timeout", severity: .red, text: "Checking this file took too long. Test it before the show.", slides: [])
    static let videoUnplayable = PreflightIssue(
        id: "video.unplayable", severity: .red, text: "This video cannot be played. Convert it to H.264 (MP4).", slides: [])
    static let videoReference = PreflightIssue(
        id: "video.reference", severity: .red, text: "This video is only a link to another file. Ask for the full video.",
        slides: [])
    static let videoProtected = PreflightIssue(
        id: "video.protected", severity: .red, text: "This video is copy-protected and cannot be shown.", slides: [])
    static let videoTruncated = PreflightIssue(
        id: "video.truncated", severity: .red, text: "The video is incomplete and will stop early.", slides: [])
    static let videoSoundUnplayable = PreflightIssue(
        id: "video.sound-unplayable", severity: .amber, text: "The sound of this video cannot be played on this Mac.",
        slides: [])
    static let videoSoundFirst = PreflightIssue(
        id: "video.sound-first", severity: .amber,
        text: "The sound starts before the picture; that part will not be heard.", slides: [])
    static let videoHeavy = PreflightIssue(
        id: "video.heavy", severity: .amber, text: "This Mac may not play this video smoothly.", slides: [])
    static let videoHEVC = PreflightIssue(
        id: "video.hevc", severity: .note, text: "The video uses HEVC. It plays here but may not on other computers.",
        slides: [])
}

/// The checks of one video file, done within `limits.openSeconds`.
///
/// A cancelled task gets an empty list: the caller checks for cancellation before it takes that for a good file.
func checkVideo(_ url: URL, limits: LibraryLimits = LibraryLimits(),
                abandoned: AbandonedWork = .shared) async -> [PreflightIssue] {
    await issuesWithin(seconds: limits.openSeconds, abandoned: abandoned) {
        let structure = try await runBlocking(stall: nil, abandoned: abandoned) { probe in
            FileBytes(url).map {
                boxStructure(of: $0, maxBoxes: limits.structureParts, isCancelled: { probe.isCancelled })
            } ?? .unknown
        }
        let played = await playerIssues(url, limits: limits)
        return switch structure {
        case .cut: [.videoTruncated] + played
        case .broken: [.fileDamaged] + played
        case .whole, .unknown: played
        }
    }
}

/// What `work` finds, or `check.timeout` when it takes longer than `seconds`. Empty when the task is cancelled.
func issuesWithin(seconds: TimeInterval, abandoned: AbandonedWork,
                  _ work: @escaping @Sendable () async throws -> [PreflightIssue]) async -> [PreflightIssue] {
    do {
        return try await withDeadline(seconds: seconds, abandoned: abandoned, work)
    } catch is CancellationError {
        return []
    } catch BlockingError.timedOut {
        return [.checkTimeout]
    } catch {
        return [.fileDamaged]
    }
}

/// What AVFoundation says of the file, opened as the player opens it: nothing outside the file is read.
private func playerIssues(_ url: URL, limits: LibraryLimits) async -> [PreflightIssue] {
    let asset = AVURLAsset(
        url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
    do {
        let (tracks, isPlayable, duration, isProtected) =
            try await asset.load(.tracks, .isPlayable, .duration, .hasProtectedContent)
        // Such a file says nothing else worth knowing.
        for track in tracks where try await !track.load(.isSelfContained) { return [.videoReference] }

        var issues: [PreflightIssue] = []
        var pictureStart: Double?
        var soundStart: Double?
        var decodableSounds: [Bool] = [] // of each enabled sound track
        for track in tracks where track.mediaType == .video || track.mediaType == .audio {
            let (isEnabled, segments) = try await track.load(.isEnabled, .segments)
            guard isEnabled else { continue }
            let start = segments.first { !$0.isEmpty }?.timeMapping.target.start.seconds
            if track.mediaType == .audio {
                let isDecodable = try await track.load(.isDecodable)
                decodableSounds.append(isDecodable)
                if isDecodable, let start { soundStart = min(start, soundStart ?? start) }
            } else if pictureStart == nil { // the track the player shows
                pictureStart = start ?? 0
                let (size, frameRate, formats) =
                    try await track.load(.naturalSize, .nominalFrameRate, .formatDescriptions)
                let codecs = formats.map { CMFormatDescriptionGetMediaSubType($0) }
                if isHeavyVideo(size: size, frameRate: frameRate,
                                hasHardwareDecoder: codecs.allSatisfy { VTIsHardwareDecodeSupported($0) },
                                limits: limits) {
                    issues.append(.videoHeavy)
                }
                if codecs.contains(where: isHEVC) { issues.append(.videoHEVC) }
            }
        }

        // Of a video that will not play, how it would play does not matter.
        if isProtected { return [.videoProtected] }
        guard isPlayable, let pictureStart, duration.isNumeric, duration > .zero else { return [.videoUnplayable] }
        // With one track that plays, the video has sound.
        if !decodableSounds.isEmpty, !decodableSounds.contains(true) { issues.append(.videoSoundUnplayable) }
        if let soundStart, pictureStart - soundStart > limits.soundLeadSeconds {
            issues.append(.videoSoundFirst)
        }
        return issues
    } catch {
        return [.videoUnplayable]
    }
}

private func isHEVC(_ codec: CMVideoCodecType) -> Bool {
    codec == kCMVideoCodecType_HEVC || codec == 0x6865_7631 // `hvc1` and `hev1`
}

/// Too large or too fast for smooth playback. Sides are compared long with long, so that a turned or upright video
/// counts as a lying one of the same size.
func isHeavyVideo(size: CGSize, frameRate: Float, hasHardwareDecoder: Bool, limits: LibraryLimits) -> Bool {
    func isOver(_ limit: CGSize) -> Bool {
        let (width, height) = (abs(size.width), abs(size.height))
        return max(width, height) > limit.width || min(width, height) > limit.height
    }
    return isOver(limits.videoSize) || frameRate > limits.videoFrameRate
        || (!hasHardwareDecoder && isOver(limits.softwareVideoSize))
}
