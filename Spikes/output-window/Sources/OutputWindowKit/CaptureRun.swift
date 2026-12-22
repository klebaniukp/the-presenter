import Foundation

/// The capture of one window into ours. Nothing here may block: `OutputSession` needs the main thread.
@MainActor
public protocol CaptureStream: AnyObject {
    /// Seconds on the clock of the frames' times.
    var now: Double { get }
    /// Why the stream stopped by itself; nil while it runs.
    var failure: String? { get }
    /// Where the frames could not be drawn, since the start.
    var layerFailures: LayerFailures { get }
    /// Starts capturing the window at its native pixels.
    func start(windowID: Int, _ permit: CapturePermit) async throws
    /// Forgets every frame so far.
    func reset()
    /// Ends the capture and returns the frames since the last `reset`. Again, it returns the same.
    @discardableResult func stop() -> [CapturedFrame]
    /// Writes the first or the last complete frame since `reset` as PNG. False if there is none.
    func save(_ frame: KeptFrame, to url: URL) throws -> Bool
}

public enum KeptFrame: Sendable {
    case first, last
}

/// Seconds without a window of ours, for the owner to go to the slide with the video.
private let slideTime = 10.0
/// Seconds after the picture appears in which frames do not count.
private let pictureSettling = 1.0
private let captureTime = 20.0

/// Rows 13 to 15, the rows of the session's run, in that order. Like the other measurements it has to
/// run inside `measure`. The frames are saved only if the whole measurement was made. `scale`: pixels
/// per point of the target display, not taken from ScreenCaptureKit; nil if unknown.
@MainActor
public func capture(
    _ session: OutputSession, engine: Engine, enginePID: Int, level: Int, permit: CapturePermit,
    stream: any CaptureStream, scale: Double?, framesIn directory: URL
) async throws {
    let run = session.run
    func lose(_ reason: String) throws {
        session.finish()
        try run.finishRest(reason: reason)
    }

    let baseline = session.desktop.windows()
    run.say(
        "The video must keep playing for the whole measurement: one of at least 40 s, or a loop. "
            + "Let it play until the copy is gone.")
    run.say("Start the \(engine.name) show now. If it is running already, end it and start it again.")
    let show: Window
    switch await waitForShow(session, engine: engine, enginePID: enginePID, baseline: baseline) {
    case .found(let window): show = window
    case .elsewhere: return try lose("the show is on another display")
    case .none: return try lose("no show appeared")
    case .interrupted: return
    }

    /// Looks every interval for `seconds`. False: the run cannot go on. After an exit, `measure` says so.
    func watch(_ seconds: Double, _ sample: ([Window]) -> Void = { _ in }) async throws -> Bool {
        let start = session.clock.steady
        while session.clock.steady - start < seconds {
            guard await session.pause() else { return false }
            let windows = session.desktop.windows()
            // The captured window itself: another one in its place would not be in the picture.
            let captured = windows.filter { $0.id == show.id }
            let reason: String? =
                if showWindow(enginePID: enginePID, on: session.startDisplay, baseline: baseline, now: captured) == nil {
                    "the show disappeared"
                } else if case .hide = session.current {
                    "the display went away"
                } else {
                    stream.failure
                }
            if let reason {
                try lose(reason)
                return false
            }
            sample(windows)
        }
        return true
    }

    run.say("Show found: layer \(show.layer). Go to the slide with the video; the copy appears in 10 s.")
    guard try await watch(slideTime) else { return }

    // For row 15, from the window list: what the capture should have, whatever the stream says.
    let bounds = session.desktop.windows().first { $0.id == show.id }?.bounds ?? show.bounds
    let native = scale.map {
        PixelSize(width: Int((bounds.width * $0).rounded()), height: Int((bounds.height * $0).rounded()))
    }

    // The window first: the time limit then also covers a stream that never starts.
    try session.prepareWindow(level: level)
    try await stream.start(windowID: show.id, permit)
    defer { stream.stop() }
    session.orderIn()
    guard try await watch(pictureSettling) else { return }

    stream.reset()
    let start = stream.now
    var samples = 0
    var hidden = 0
    guard
        try await watch(
            captureTime,
            { windows in
                samples += 1
                let visible = session.ourWindow(in: windows).map { pictureVisible(ours: $0.id, windows: windows) }
                if visible != true { hidden += 1 }
            })
    else { return }
    let end = stream.now
    let frames = stream.stop()
    session.orderOut()

    // Before `finish`: after that the process has one second left.
    let files = frameFiles(in: directory, run: run.sink.id)
    var written = 0
    var failed = false
    for (frame, file) in [(KeptFrame.first, files.first), (.last, files.last)] {
        do {
            guard try stream.save(frame, to: file) else { continue }
            written += 1
            run.say("Saved \(file.lastPathComponent) in runs/.")
        } catch {
            failed = true
            run.say("\(file.lastPathComponent) could not be saved: \(error)")
        }
    }
    // A write that failed may have left part of a file.
    if written > 0 || failed { run.say("Delete the .png files in runs/ after the session: they show your slides.") }
    session.finish()

    var outcomes = captureOutcomes(
        frames, from: start, to: end, native: native, samples: samples, hidden: hidden,
        layerFailures: stream.layerFailures)
    if outcomes[2].note.isEmpty, written < 2 { outcomes[2].note = "\(written) of 2 frames saved" }
    for (row, outcome) in zip(run.rows, outcomes) { try run.finish(row, outcome) }
}
