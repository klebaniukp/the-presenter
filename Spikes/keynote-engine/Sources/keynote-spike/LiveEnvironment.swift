import AppKit
import EngineKit
import KeynoteSpikeKit

/// The real system. Building it sends nothing and launches nothing.
func liveEnvironment(arguments: [String]) -> Environment {
    let runs = runsDirectory()
    let name = arguments.first { subcommandNames.contains($0) } ?? "run"
    var log: RunLog?
    // Read once: `app` is asked on every poll, and this lookup would coarsen the lag readings.
    let version = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Keynote.bundleIdentifier)
        .flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
    return Environment(
        sender: AppleEventSender(bundleIdentifier: Keynote.bundleIdentifier),
        askingSender: AppleEventSender(bundleIdentifier: Keynote.bundleIdentifier, mayPromptForConsent: true),
        app: {
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: Keynote.bundleIdentifier)
                .first.map { Int($0.processIdentifier) }
            return AppStatus(pid: pid, version: version)
        },
        windows: { WindowProbe.windows(ofProcess: $0) },
        displays: { WindowProbe.displays() },
        frontmost: { FocusProbe.frontmost() },
        openDeck: openWithoutActivating,
        pause: { Thread.sleep(forTimeInterval: $0.seconds) },
        output: { print($0) },
        log: { record in
            do {
                // Created on the first record, so that `--help` and `table` leave no empty file.
                let file = try log ?? RunLog(directory: runs, name: name)
                log = file
                try file.append(record)
            } catch {
                print("Warning: could not write the run log: \(error.localizedDescription)")
            }
        },
        readLog: { try RunLog.read(directory: runs) })
}

/// `Spikes/keynote-engine/runs/`, found from the built tool, which lives under the package's `.build`.
/// A copy of the tool elsewhere writes `runs/` in the current directory.
private func runsDirectory() -> URL {
    var url = Bundle.main.executableURL?.resolvingSymlinksInPath()
    while let current = url, current.pathComponents.count > 1 {
        if current.lastPathComponent == ".build" {
            return current.deletingLastPathComponent().appending(path: "runs")
        }
        url = current.deletingLastPathComponent()
    }
    return URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "runs")
}

private struct OpenError: LocalizedError {
    let errorDescription: String?
}

private final class Completion: @unchecked Sendable {
    private let lock = NSLock()
    private var result: (done: Bool, error: String?) = (false, nil)

    var value: (done: Bool, error: String?) { lock.withLock { result } }
    func finish(_ error: Error?) { lock.withLock { result = (true, error?.localizedDescription) } }
}

/// Opens through LaunchServices with `activates = false`, launching Keynote if needed.
private func openWithoutActivating(_ deck: URL) throws {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Keynote.bundleIdentifier) else {
        throw OpenError(errorDescription: "Keynote is not installed")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    let completion = Completion()
    NSWorkspace.shared.open([deck], withApplicationAt: app, configuration: configuration) { _, error in
        completion.finish(error)
    }
    let deadline = ContinuousClock.now + DefaultTimeout.openOrStart
    while !completion.value.done, ContinuousClock.now < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        Thread.sleep(forTimeInterval: 0.01)
    }
    let result = completion.value
    guard result.done else { throw OpenError(errorDescription: "macOS did not finish opening it in time") }
    if let error = result.error { throw OpenError(errorDescription: error) }
}
