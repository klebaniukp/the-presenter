import AppKit
import EngineKit

// Everything runs on the main thread: the focus and running-app readings are only current there.
// The Apple Events themselves go out on the sender's own queue.

/// `Spikes/powerpoint-engine/runs/`, ignored by git, wherever the tool is started from.
private let runsDirectory = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "runs")

private func powerPoint() -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: powerPointBundleIdentifier).first
}

private func powerPointURL() -> URL? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: powerPointBundleIdentifier)
}

private struct OpenError: LocalizedError {
    let errorDescription: String?
}

private final class Completion: @unchecked Sendable {
    var error: (any Error)?  // written before the semaphore is signalled, read after the wait
    let done = DispatchSemaphore(value: 0)
}

/// Asks Launch Services to open the file in PowerPoint without bringing it forward.
private func openInPowerPoint(_ file: URL) throws {
    guard let app = powerPointURL() else { throw OpenError(errorDescription: "PowerPoint is not installed") }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    let completion = Completion()
    NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration) { _, error in
        completion.error = error
        completion.done.signal()
    }
    let deadline = ContinuousClock.now + DefaultTimeout.openOrStart
    while completion.done.wait(timeout: .now()) != .success {
        guard ContinuousClock.now < deadline else { throw OpenError(errorDescription: "no answer from the system") }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    if let error = completion.error { throw error }
}

private func run() -> Int32 {
    let invocation: Invocation
    do throws(UsageError) {
        invocation = try parse(
            Array(CommandLine.arguments.dropFirst()),
            directory: URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory))
    } catch {
        print("usage error: \(error.message)\n\n\(usage)")
        return 2
    }

    // The log file is only created once there is something to write.
    var log: RunLog?
    let environment = Environment(
        sender: AppleEventSender(
            bundleIdentifier: powerPointBundleIdentifier,
            mayPromptForConsent: invocation.command == .probe(ask: true)),
        appPID: { powerPoint().map { Int($0.processIdentifier) } },
        appVersion: {
            powerPointURL().flatMap(Bundle.init(url:))?
                .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        },
        windows: { WindowProbe.windows(ofProcess: $0) },
        displays: { WindowProbe.displays() },
        frontmost: { FocusProbe.frontmost() },
        openFile: openInPowerPoint,
        output: { line in
            print(line)
            fflush(stdout)  // `watch` is read while it runs
        },
        log: { record in
            do {
                if log == nil { log = try RunLog(directory: runsDirectory, name: "powerpoint") }
                try log?.append(record)
            } catch {
                print("warning: could not write the run log: \(error.localizedDescription)")
            }
        })
    return Session(environment: environment, override: invocation.timeout).run(invocation.command, runs: runsDirectory)
}

exit(run())
