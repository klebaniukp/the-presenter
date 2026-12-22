import ClickerKit
import Foundation

// Everything between `preflight` and the end of the process, for real or made-up devices. No IOKit here.

/// Opens and closes devices, and reports what they send and that something was connected or has gone.
public protocol LiveDevices: DeviceOpener {
    /// Both are called on the capture queue only.
    func start(onEvent: @escaping (KeyEvent, UInt64) -> Void, onChange: @escaping () -> Void)
}

/// Written at once, without a buffer, and without a crash if Terminal is gone.
@Sendable public func say(_ text: String) {
    try? FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
}

/// Arms the exits, and only then lets the session open its first device. The process ends with the run.
/// `devices` gets the capture queue, `tap` the exits with the tap's thread. `folder` is where `learn` stores
/// the profile.
///
/// Not on the main actor, nor is `readLines`: their closures run on the capture queue, and one that
/// belonged to the main actor would trap there.
public func runSession(
    _ clearance: Clearance, registry: any DeviceRegistry, devices makeDevices: (DispatchQueue) -> any LiveDevices,
    tap makeTap: (SystemExits) -> any EventTapping, log: any RecordSink, folder: URL,
    mappingSet: @escaping @Sendable () -> Bool?
) -> Never {
    let exits = SystemExits()
    let devices = makeDevices(exits.capture)
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    let session = CaptureSession(
        clearance,
        CaptureSession.Surroundings(
            registry: registry, opener: devices, clock: SystemClock(), sources: exits, sink: log, pid: getpid(),
            timebase: (timebase.numer, timebase.denom), say: say,
            save: { profile in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(profile).write(to: folder.appending(path: "\(profile.alias).json"), options: .atomic)
            },
            mappingSet: mappingSet, block: { block($0, exits) }, crash: { abort() },
            done: { code in
                // What was typed for the proof must not run as a command in the shell.
                tcflush(STDIN_FILENO, TCIFLUSH)
                _exit(code)
            }, tap: makeTap(exits)))
    exits.repeating(every: .milliseconds(250), on: exits.capture) { session.tick() }
    readLines(on: exits) { session.line($0) }
    exits.capture.async {
        devices.start(
            onEvent: { session.handle($0, receivedAt: $1) }, onChange: { session.devicesChanged() })
        session.start()
    }
    exits.capture.activate()
    dispatchMain()
}

/// Blocks a thread for good, as a call that never returns would. Called on the capture queue.
private func block(_ thread: Watched, _ exits: SystemExits) {
    guard thread == .tap, let loop = exits.tapLoop else { while true { sleep(60) } }
    CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { while true { sleep(60) } }
    CFRunLoopWakeUp(loop)
}

/// Lines typed in Terminal, on the capture queue.
private func readLines(on exits: SystemExits, _ action: @escaping @Sendable (String) -> Void) {
    let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: exits.capture)
    input.setEventHandler { [weak input] in
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        guard count > 0 else {
            input?.cancel()
            return
        }
        for line in String(decoding: buffer[..<count], as: UTF8.self).split(separator: "\n") { action(String(line)) }
    }
    input.resume()
    exits.keep(input)
}
