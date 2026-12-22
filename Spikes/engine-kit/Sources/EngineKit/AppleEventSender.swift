import AppKit

/// Sends an event once and waits for the reply. Faked in tests (`EngineKitTesting.FakeSender`).
public protocol EventSending: Sendable {
    func send(_ event: AppleEvent, timeout: Duration) throws(AEFailure) -> AEValue
}

public enum DefaultTimeout {
    public static let command: Duration = .seconds(2)
    public static let openOrStart: Duration = .seconds(30)
    public static let export: Duration = .seconds(300)
}

/// Sends raw Apple Events to one app, one at a time, on its own serial queue.
///
/// `send` blocks the calling thread until the reply or the timeout, but the event itself never goes out
/// on the main thread. The app must already run; nothing here launches it.
public final class AppleEventSender: EventSending {
    private let queue: DispatchQueue
    private let options: NSAppleEventDescriptor.SendOptions
    private let target: @Sendable () throws(AEFailure) -> NSAppleEventDescriptor

    /// - Parameter mayPromptForConsent: only `probe --ask` passes true. Otherwise a send without
    ///   permission fails with `needsConsent` and no prompt appears.
    public convenience init(bundleIdentifier: String, mayPromptForConsent: Bool = false) {
        self.init(label: bundleIdentifier, mayPromptForConsent: mayPromptForConsent) { () throws(AEFailure) in
            // This lookup is current even when the main run loop is not running; NSWorkspace's list is not.
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
            else { throw AEFailure(code: Int(procNotFound)) }
            return NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        }
    }

    init(
        label: String, mayPromptForConsent: Bool = false,
        target: @escaping @Sendable () throws(AEFailure) -> NSAppleEventDescriptor
    ) {
        queue = DispatchQueue(label: "app.presenter.spike.events.\(label)", qos: .userInitiated)
        options = Self.options(mayPromptForConsent: mayPromptForConsent)
        self.target = target
    }

    static func options(mayPromptForConsent: Bool) -> NSAppleEventDescriptor.SendOptions {
        var options: NSAppleEventDescriptor.SendOptions = [.waitForReply, .neverInteract]
        if !mayPromptForConsent {
            options.insert(.init(rawValue: UInt(kAEDoNotPromptForUserConsent)))
        }
        return options
    }

    public func send(_ event: AppleEvent, timeout: Duration) throws(AEFailure) -> AEValue {
        dispatchPrecondition(condition: .notOnQueue(queue))
        let result = ResultBox()
        let done = DispatchSemaphore(value: 0)
        // Not queue.sync: that runs the block on the calling thread, which may be the main one.
        queue.async { [target, options] in
            result.value = Result { () throws(AEFailure) in
                try Self.sendOnce(event, to: target(), options: options, timeout: timeout)
            }
            done.signal()
        }
        done.wait()
        return try result.value.get()
    }

    private static func sendOnce(
        _ event: AppleEvent, to target: NSAppleEventDescriptor,
        options: NSAppleEventDescriptor.SendOptions, timeout: Duration
    ) throws(AEFailure) -> AEValue {
        let descriptor = try event.descriptor(target: target)
        let reply: NSAppleEventDescriptor
        do {
            reply = try descriptor.sendEvent(options: options, timeout: interval(timeout))
        } catch {
            throw AEFailure(code: (error as NSError).code)
        }
        return try value(ofReply: reply)
    }

    /// Zero and negative values have special meanings for the system ("default", "wait forever"),
    /// so the shortest timeout is one tick.
    static func interval(_ timeout: Duration) -> TimeInterval {
        max(timeout.seconds, 1.0 / 60)
    }

    /// The app reports its own errors inside the reply.
    static func value(ofReply reply: NSAppleEventDescriptor) throws(AEFailure) -> AEValue {
        if let code = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, code != 0 {
            let message = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue
            throw AEFailure(code: Int(code), message: message)
        }
        return reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)).map { AEValue($0) } ?? .none
    }
}

/// Written on the queue before the semaphore is signalled, read after the wait: never concurrently.
private final class ResultBox: @unchecked Sendable {
    var value: Result<AEValue, AEFailure> = .failure(AEFailure(code: Int(errAEEventFailed)))
}
